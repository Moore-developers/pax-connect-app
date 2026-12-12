package controller

import (
	"context"
	"errors"
	"net/url"
	"strings"

	"google.golang.org/grpc/codes"
	"google.golang.org/grpc/status"
	"pax-connect/daemon/internal/config"
	"pax-connect/daemon/internal/importers"
	"pax-connect/daemon/internal/singbox"
	"pax-connect/daemon/internal/subfetch"
)

// sanitizeSubscriptionURLInput strips surrounding whitespace, zero-width characters,
// and accidental quotes around pasted HTTPS subscription URLs.
func sanitizeSubscriptionURLInput(raw string) string {
	s := strings.TrimSpace(raw)
	s = strings.Trim(s, "\ufeff\u200b\u200c\u200d\"'“”‘’")
	return strings.TrimSpace(s)
}

// preferredSubscriptionUA picks the optimal initial User-Agent when no custom UA was pinned.
func preferredSubscriptionUA(rawURL string) string {
	if u, err := url.Parse(rawURL); err == nil {
		flag := strings.ToLower(strings.TrimSpace(u.Query().Get("flag")))
		switch {
		case strings.Contains(flag, "sing"):
			return subfetch.SingboxUserAgent
		case strings.Contains(flag, "v2ray"), strings.Contains(flag, "shadowrocket"):
			return subfetch.FallbackUserAgent
		}
	}
	return subfetch.UserAgent
}

func shouldRetryWithFallbackUA(fetchErr error, parseErr error, itemCount int) bool {
	if fetchErr != nil {
		return errors.Is(fetchErr, subfetch.ErrForbidden) ||
			errors.Is(fetchErr, subfetch.ErrHTTP) ||
			errors.Is(fetchErr, subfetch.ErrFailed)
	}
	return itemCount == 0 && parseErr != nil && parseErr.Error() == "subscription_format_unsupported"
}

func (c *Controller) fetchAndParseSubscription(ctx context.Context, rawURL string) ([]byte, importers.ParsedBatch, error, error) {
	if c.subs == nil || c.subs.fetcher == nil {
		return nil, importers.ParsedBatch{}, nil, status.Error(codes.FailedPrecondition, "subscription_unavailable")
	}
	reqFetcher, hasReqFetcher := c.subs.fetcher.(interface {
		FetchSubscriptionRequest(context.Context, string, string) ([]byte, subfetch.Report, error)
	})
	if !hasReqFetcher {
		body, err := c.subs.fetcher.FetchSubscription(ctx, rawURL)
		if err != nil {
			return nil, importers.ParsedBatch{}, nil, err
		}
		batch, pErr := parseRouteBatch(ctx, body)
		return body, batch, pErr, nil
	}

	initialUA := preferredSubscriptionUA(rawURL)
	body, _, fetchErr := reqFetcher.FetchSubscriptionRequest(ctx, rawURL, initialUA)
	var batch importers.ParsedBatch
	var parseErr error
	if fetchErr == nil {
		batch, parseErr = parseRouteBatch(ctx, body)
	}
	if initialUA != subfetch.FallbackUserAgent && ctx.Err() == nil && shouldRetryWithFallbackUA(fetchErr, parseErr, len(batch.Items)) {
		fbBody, _, fbErr := reqFetcher.FetchSubscriptionRequest(ctx, rawURL, subfetch.FallbackUserAgent)
		if fbErr == nil {
			fbBatch, fbParseErr := parseRouteBatch(ctx, fbBody)
			if len(fbBatch.Items) > 0 || fbParseErr == nil {
				return fbBody, fbBatch, fbParseErr, nil
			}
		}
	}
	if fetchErr != nil {
		return nil, importers.ParsedBatch{}, nil, fetchErr
	}
	return body, batch, parseErr, nil
}

// parseRouteBatch is the import boundary for preview and refresh alike. A
// node that fails kernel validation is an incomplete row, not a merge input.
func parseRouteBatch(ctx context.Context, body []byte) (importers.ParsedBatch, error) {
	batch, err := importers.ParseSubscription(body)
	if len(batch.Items) == 0 {
		return batch, err
	}
	docs := make([][]byte, len(batch.Items))
	for i := range batch.Items {
		if r := batch.Items[i].Route; r != nil {
			if len(r.Document) > 0 {
				docs[i] = r.Document
			} else {
				docs[i] = config.DocumentForRoute(*r)
			}
		}
	}
	errs := singbox.ValidateImportedRouteBatch(ctx, docs)
	for i, validation := range errs {
		if validation == nil || batch.Items[i].Route == nil {
			continue
		}
		batch.Items[i].Error = catalogErrorCode(validation)
		batch.Items[i].Route = nil
	}
	if ctx.Err() != nil {
		return importers.ParsedBatch{}, ctx.Err()
	}
	return batch, err
}
