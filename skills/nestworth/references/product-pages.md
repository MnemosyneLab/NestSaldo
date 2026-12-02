# Page managed products

Use these filters on `get_products` after the
read steps in [products](products.md). Shared capture, cursor and expiry rules
are in [paging and batches](paging-and-batches.md). Continue with
`get_read_page({cursor, limit?})`.

<!-- example: scale-products -->
```json
{"limit":1}
```

<!-- example: scale-product-item -->
```json
{"captureId":"${captureId}","section":"products","id":"${productId}"}
```

Paged products retain accountId and includeClosed, plus filter.productKinds,
states and query. Sort startOn (default desc), maturityOn, displayName or state,
with productId ascending as the tie. Use get_read_item with section products for the full terms, actions and reasons from the capture. `get_products` returns bounded
pages. Do not substitute summary rows for complete revisioned terms, and do not
change live product-operation-history semantics.

## When a page fails

An empty filter match is an empty section only when hasMore is false and
nextCursor is null. A deferred section can return
zero rows and a cursor. Follow it. An oversized summary or single item fails
with too_large. Lowering limit does not recover that item. Do not omit the row
or treat the failure as absence. Discard an expired or revoked capture and
restart the original filtered read. Do not stitch two captures.
