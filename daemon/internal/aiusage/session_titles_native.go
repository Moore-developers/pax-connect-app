package aiusage

import (
	"context"
	"strings"
)

const sessionTitleChunkSize = 400

// Analysis reads indexed presentation metadata; source I/O belongs to collection.
func (s *Store) fillSessionTitles(ctx context.Context, out *Analysis) {
	if len(out.Rows) == 0 {
		return
	}
	seen := make(map[SessionKey]struct{}, len(out.Rows))
	keys := make([]SessionKey, 0, len(out.Rows))
	for _, row := range out.Rows {
		k := SessionKey{row.CLI, row.Session}
		if _, ok := seen[k]; !ok {
			seen[k] = struct{}{}
			keys = append(keys, k)
		}
	}
	titles := make(map[SessionKey]string, len(keys))
	for start := 0; start < len(keys); start += sessionTitleChunkSize {
		end := start + sessionTitleChunkSize
		if end > len(keys) {
			end = len(keys)
		}
		chunk := keys[start:end]
		var q strings.Builder
		q.WriteString(`SELECT cli,session,title FROM session_catalog WHERE (cli,session) IN (`)
		args := make([]any, 0, len(chunk)*2)
		for i, k := range chunk {
			if i > 0 {
				q.WriteByte(',')
			}
			q.WriteString(`(?,?)`)
			args = append(args, k.CLI, k.Session)
		}
		q.WriteByte(')')
		rows, err := s.r.QueryContext(ctx, q.String(), args...)
		if err != nil {
			return
		}
		for rows.Next() {
			var k SessionKey
			var title string
			if rows.Scan(&k.CLI, &k.Session, &title) != nil {
				_ = rows.Close()
				return
			}
			titles[k] = title
		}
		err = rows.Err()
		_ = rows.Close()
		if err != nil {
			return
		}
	}
	for i := range out.Rows {
		out.Rows[i].SessionTitle = titles[SessionKey{out.Rows[i].CLI, out.Rows[i].Session}]
	}
	for i := range out.Requests {
		out.Requests[i].SessionTitle = titles[SessionKey{out.Requests[i].CLI, out.Requests[i].Session}]
	}
}
