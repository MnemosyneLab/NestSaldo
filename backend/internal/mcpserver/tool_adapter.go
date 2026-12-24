package mcpserver

import (
	"context"

	"github.com/MnemosyneLab/NestSaldo/backend/v2/internal/agentcapability"
	"github.com/MnemosyneLab/NestSaldo/backend/v2/internal/version"
	"github.com/modelcontextprotocol/go-sdk/mcp"
)

// toolSet is only a construction adapter. Business registrations and handlers
// use transport-independent definitions; no SDK server exists for local calls.
type toolSet struct {
	*agentcapability.Registry
	server *mcp.Server
	pages  map[string]func(context.Context, []byte, int) (any, error)
	paging *pageCodec
}

const discoveryPageSize = 22

func newToolSet(instructions string, external bool) *toolSet {
	set := &toolSet{paging: &pageCodec{key: newBoundedReadCache().key}, Registry: agentcapability.New(instructions), pages: map[string]func(context.Context, []byte, int) (any, error){}}
	if external {
		set.server = mcp.NewServer(&mcp.Implementation{Name: serverName, Version: version.Version}, &mcp.ServerOptions{Instructions: instructions, PageSize: discoveryPageSize})
	}
	return set
}

func registerTool[I any](set *toolSet, definition *agentcapability.Definition, handler func(context.Context, I) (Response, error)) {
	if definition.OutputSchema == nil {
		if definition.Effect != agentcapability.Write {
			definition.OutputSchema = readOutputSchema(definition.Name)
		}
		if definition.OutputSchema == nil {
			definition.OutputSchema = compactObjectOutputSchema()
		}
	}
	agentcapability.Add(set.Registry, definition, handler)
	if set.server == nil {
		return
	}
	d, err := set.Definition(definition.Name)
	if err != nil {
		panic(err)
	}
	tool := sdkTool(d)
	call := func(ctx context.Context, input I) (*mcp.CallToolResult, Response, error) {
		output, err := agentcapability.CallValidated[I, Response](ctx, set.Registry, d.Name, input)
		if err != nil {
			return nil, output, err
		}
		// A non-nil empty Content suppresses the SDK's duplicate JSON text.
		// Successful clients consume StructuredContent; SDK errors retain text.
		return &mcp.CallToolResult{Content: []mcp.Content{}}, output, nil
	}
	// Keep the SDK's original typed validation, defaults, decoding, structured
	// errors and structured envelope. External tools acquire no App approval gate.
	mcp.AddTool(set.server, tool, func(ctx context.Context, _ *mcp.CallToolRequest, input I) (*mcp.CallToolResult, Response, error) {
		return call(ctx, input)
	})
}

func (s *Service) tools(mode string) *mcp.Server { return s.buildToolSet(mode, true).server }

func (s *Service) toolRegistry(mode string) *agentcapability.Registry {
	return s.buildToolSet(mode, false).Registry
}

// Derive production response policy from the authoritative effect allowlist.
// Execution/recovery receipts never enter the read buffer, even as tools grow.
func (set *toolSet) readResponseTools() map[string]bool {
	names := map[string]bool{}
	for _, d := range set.Definitions() {
		names[d.Name] = d.Effect != agentcapability.Write && d.Name != "get_operation"
	}
	return names
}

// All tools publish an explicit object-only outputSchema so strict clients
// (Cursor) accept every tools/list page and every MCP client reliably reads
// structuredContent without expecting duplicate text content.
func sdkTool(d agentcapability.Definition) *mcp.Tool {
	tool := &mcp.Tool{Name: d.Name, Description: d.Description, InputSchema: d.InputSchema, OutputSchema: d.OutputSchema}
	if a := d.Annotations; a != nil {
		tool.Annotations = &mcp.ToolAnnotations{ReadOnlyHint: a.ReadOnlyHint, DestructiveHint: a.DestructiveHint, IdempotentHint: a.IdempotentHint, OpenWorldHint: a.OpenWorldHint}
	}
	return tool
}
