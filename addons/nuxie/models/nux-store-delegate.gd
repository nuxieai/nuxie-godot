class_name NuxStoreDelegate
extends RefCounted

enum PurchaseStatus { COMPLETED, CANCELED, FAILED, PENDING }

## Return a NuxStoreProduct, null (not found), or Dictionary {"errorCode": "offline"|"timeout"|"other", "errorMessage": "..."}.
func product(_product_id: String) -> Variant:
	return null

## Return a bool or Dictionary {"errorCode": "offline"|"timeout"|"other", "errorMessage": "..."}.
## Defaults to checking `product(product_id).owned` and propagating store errors.
func has(product_id: String) -> Variant:
	var item: Variant = await product(product_id)
	if item is NuxStoreProduct:
		return item.owned
	if item is Dictionary and item.has("errorCode"):
		return item
	return false

## Return PurchaseStatus (COMPLETED, CANCELED, FAILED, PENDING).
func purchase(_product_id: String) -> PurchaseStatus:
	return PurchaseStatus.FAILED

## Return PurchaseStatus (COMPLETED, CANCELED, FAILED, PENDING).
func restore() -> PurchaseStatus:
	return PurchaseStatus.FAILED
