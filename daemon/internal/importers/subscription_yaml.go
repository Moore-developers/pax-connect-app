package importers

import (
	"encoding/json"
	"io"
	"strconv"
	"strings"

	"gopkg.in/yaml.v3"
	"pax-connect/daemon/internal/config"
)

const maxYAMLExpansionSteps = 10000

func parseClashSubscription(text string) (ParsedBatch, error) {
	d := yaml.NewDecoder(strings.NewReader(text))
	var document, trailing yaml.Node
	if d.Decode(&document) != nil || len(document.Content) != 1 || d.Decode(&trailing) != io.EOF {
		return ParsedBatch{}, errImportFormat
	}
	root := document.Content[0]
	for root.Kind == yaml.AliasNode && root.Alias != nil {
		root = root.Alias
	}
	// Support pasting either a single Clash node mapping, a bare proxy list `- {name: ...}`,
	// or a full Clash document with `proxies:`.
	if root.Kind == yaml.SequenceNode && root.ShortTag() == "!!seq" {
		if len(root.Content) == 0 {
			return ParsedBatch{}, errImportEmpty
		}
		if len(root.Content) > maxSubscriptionItems {
			return ParsedBatch{}, errImportTooLarge
		}
		budget := maxYAMLExpansionSteps
		batch := ParsedBatch{Items: make([]ParsedItem, 0, len(root.Content))}
		for _, node := range root.Content {
			batch.Items = append(batch.Items, parseClashProxy(node, &budget))
		}
		return batch, nil
	}

	fields, err := yamlMapping(root)
	if err != nil {
		return ParsedBatch{}, errImportFormat
	}
	// Single proxy node mapping pasted directly (has `name` + `type` + `server`, no `proxies`).
	if fields["proxies"] == nil && fields["proxy-providers"] == nil && fields["name"] != nil && fields["type"] != nil && fields["server"] != nil {
		budget := maxYAMLExpansionSteps
		return ParsedBatch{Items: []ParsedItem{parseClashProxy(root, &budget)}}, nil
	}

	proxies, providers := fields["proxies"], fields["proxy-providers"]
	if providers != nil {
		pNode := derefAlias(providers)
		if pNode.Kind != yaml.MappingNode || pNode.ShortTag() != "!!map" {
			return ParsedBatch{}, errImportFormat
		}
		providers = pNode
	}
	hasProviders := providers != nil && len(providers.Content) > 0
	if proxies == nil {
		if hasProviders {
			return ParsedBatch{}, errRemoteProvider
		}
		return ParsedBatch{}, errImportFormat
	}
	proxies = derefAlias(proxies)
	if proxies.Kind != yaml.SequenceNode || proxies.ShortTag() != "!!seq" {
		return ParsedBatch{}, errImportFormat
	}
	if len(proxies.Content) == 0 {
		if hasProviders {
			return ParsedBatch{}, errRemoteProvider
		}
		return ParsedBatch{}, errImportEmpty
	}
	count := len(proxies.Content)
	if hasProviders {
		count++
	}
	if count > maxSubscriptionItems {
		return ParsedBatch{}, errImportTooLarge
	}
	budget := maxYAMLExpansionSteps
	batch := ParsedBatch{Items: make([]ParsedItem, 0, count)}
	for _, node := range proxies.Content {
		batch.Items = append(batch.Items, parseClashProxy(node, &budget))
	}
	if hasProviders {
		line := providers.Line
		for index, key := range root.Content {
			if index%2 == 0 && key.Value == "proxy-providers" {
				line = key.Line
				break
			}
		}
		batch.Items = append(batch.Items, ParsedItem{Line: line, Error: errRemoteProvider.Error()})
	}
	return batch, nil
}

func derefAlias(n *yaml.Node) *yaml.Node {
	for steps := 0; n != nil && n.Kind == yaml.AliasNode && n.Alias != nil && steps < 16; steps++ {
		n = n.Alias
	}
	return n
}

func parseClashProxy(node *yaml.Node, budget *int) ParsedItem {
	item := ParsedItem{Line: node.Line}
	value, err := yamlJSONValue(node, 0, budget)
	if err != nil {
		item.Error = err.Error()
		return item
	}
	mapped, ok := value.(map[string]any)
	if !ok {
		item.Error = config.ErrRouteDocument.Error()
		return item
	}
	name, _ := coerceString(mapped["name"])
	protocol, _ := coerceString(mapped["type"])
	protocol = strings.ToLower(strings.TrimSpace(protocol))
	item.Name, item.Protocol = itemDisplay(name, protocol)
	if item.Name == "" || item.Protocol == "" {
		item.Error = config.ErrRouteDocument.Error()
		return item
	}
	raw, _ := json.Marshal(mapped)
	if len(raw) > config.MaxDocumentBytes {
		item.Error = errImportTooLarge.Error()
		return item
	}
	route, convErr := convertClashProxy(mapped, item.Name, item.Protocol)
	if convErr != nil {
		item.Error = convErr.Error()
		return item
	}
	item.Route = &route
	item.Name = route.Name
	item.Protocol = route.ProtocolName
	return item
}

func yamlString(n *yaml.Node) string {
	n = derefAlias(n)
	if n == nil || n.Kind != yaml.ScalarNode {
		return ""
	}
	switch n.ShortTag() {
	case "!!str", "!!int", "!!float":
		return n.Value
	}
	return ""
}

func yamlMapping(n *yaml.Node) (map[string]*yaml.Node, error) {
	n = derefAlias(n)
	if n == nil || n.Kind != yaml.MappingNode || n.ShortTag() != "!!map" {
		return nil, config.ErrRouteDocument
	}
	m := make(map[string]*yaml.Node, len(n.Content)/2)
	for i := 0; i < len(n.Content); i += 2 {
		keyNode := n.Content[i]
		valNode := n.Content[i+1]
		if keyNode.Kind == yaml.ScalarNode && (keyNode.ShortTag() == "!!merge" || keyNode.Value == "<<") {
			continue
		}
		key := yamlString(keyNode)
		if key == "" || m[key] != nil {
			return nil, config.ErrRouteDocument
		}
		m[key] = valNode
	}
	return m, nil
}

// yamlJSONValue expands YAML anchors/aliases and `<<:` merge mappings under a strict
// total step budget (maxYAMLExpansionSteps) and depth limit (32) so Billion Laughs bombs
// are impossible while real-world templated Clash subscriptions import 100%.
func yamlJSONValue(node *yaml.Node, depth int, budget *int) (any, error) {
	if depth > 32 || node == nil {
		return nil, config.ErrRouteDocument
	}
	*budget--
	if *budget < 0 {
		return nil, errImportTooLarge
	}
	if node.Kind == yaml.AliasNode {
		if node.Alias == nil {
			return nil, config.ErrRouteDocument
		}
		return yamlJSONValue(node.Alias, depth+1, budget)
	}
	switch node.Kind {
	case yaml.MappingNode:
		if node.ShortTag() != "!!map" {
			return nil, config.ErrRouteDocument
		}
		result := make(map[string]any, len(node.Content)/2)
		explicit := make(map[string]bool, len(node.Content)/2)
		var merges []*yaml.Node
		for i := 0; i < len(node.Content); i += 2 {
			keyNode := node.Content[i]
			valNode := node.Content[i+1]
			if keyNode.Kind == yaml.ScalarNode && (keyNode.ShortTag() == "!!merge" || keyNode.Value == "<<") {
				merges = append(merges, valNode)
				continue
			}
			key := yamlString(keyNode)
			if key == "" || explicit[key] {
				return nil, config.ErrRouteDocument
			}
			val, err := yamlJSONValue(valNode, depth+1, budget)
			if err != nil {
				return nil, err
			}
			explicit[key] = true
			result[key] = val
		}
		for _, mergeTarget := range merges {
			if err := applyYAMLMerge(result, mergeTarget, depth+1, budget); err != nil {
				return nil, err
			}
		}
		return result, nil
	case yaml.SequenceNode:
		if node.ShortTag() != "!!seq" {
			return nil, config.ErrRouteDocument
		}
		result := make([]any, 0, len(node.Content))
		for _, child := range node.Content {
			value, err := yamlJSONValue(child, depth+1, budget)
			if err != nil {
				return nil, err
			}
			result = append(result, value)
		}
		return result, nil
	case yaml.ScalarNode:
		switch node.ShortTag() {
		case "!!str":
			return node.Value, nil
		case "!!int":
			if len(node.Value) > 1 && node.Value[0] == '0' && !strings.HasPrefix(node.Value, "0x") && !strings.HasPrefix(node.Value, "0X") {
				return node.Value, nil
			}
			var value int64
			if node.Decode(&value) == nil {
				return value, nil
			}
			if u, err := strconv.ParseUint(node.Value, 0, 64); err == nil {
				return strconv.FormatUint(u, 10), nil
			}
		case "!!float":
			var value float64
			if node.Decode(&value) == nil {
				return value, nil
			}
		case "!!bool":
			var value bool
			if node.Decode(&value) == nil {
				return value, nil
			}
		case "!!null":
			return nil, nil
		}
	}
	return nil, config.ErrRouteDocument
}

func applyYAMLMerge(dst map[string]any, mergeNode *yaml.Node, depth int, budget *int) error {
	target := derefAlias(mergeNode)
	if target == nil {
		return config.ErrRouteDocument
	}
	if target.Kind == yaml.SequenceNode {
		for _, elem := range target.Content {
			if err := applyYAMLMerge(dst, elem, depth+1, budget); err != nil {
				return err
			}
		}
		return nil
	}
	val, err := yamlJSONValue(target, depth+1, budget)
	if err != nil {
		return err
	}
	m, ok := val.(map[string]any)
	if !ok {
		return config.ErrRouteDocument
	}
	for k, v := range m {
		if _, exists := dst[k]; !exists {
			dst[k] = v
		}
	}
	return nil
}
