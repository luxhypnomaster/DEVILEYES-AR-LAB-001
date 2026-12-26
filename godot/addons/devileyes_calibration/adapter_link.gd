class_name CalibrationAdapterLink
extends RefCounted

## Adapter reader returns {quaternion_xyzw, timestamp_ns, clock, source}.
## The reader must not write the Camera3D. Legacy mode keeps its current owner.
var reader: Callable
var last_rotation: Quaternion
var last_origin: Vector3
var initial_sample: Quaternion
var registered := false

func attach(pose_reader: Callable) -> void:
	reader=pose_reader
	registered=false

func register_reference(transform: Transform3D, sample: Quaternion) -> bool:
	if not transform.is_finite() or not sample.is_finite() or sample.length_squared()<.5:
		return false
	last_rotation=transform.basis.get_rotation_quaternion()
	last_origin=transform.origin
	initial_sample=sample.normalized()
	registered=true
	return true

func predict(sample_ns: int) -> Dictionary:
	if not reader.is_valid() or not registered:
		return {"valid":false,"reason":"Требуется исходная привязка адаптера"}
	var reading: Variant=reader.call(sample_ns)
	if not reading is Dictionary or not reading.get("quaternion_xyzw") is Array:
		return {"valid":false,"reason":"Нет измерения адаптера"}
	var arr: Array=reading.quaternion_xyzw
	if arr.size()!=4 or reading.get("clock")!="realtime":
		return {"valid":false,"reason":"Неизвестная временная шкала адаптера"}
	var q:=Quaternion(arr[0],arr[1],arr[2],arr[3])
	if not q.is_finite() or q.length_squared()<.5:
		return {"valid":false,"reason":"Невалидная ориентация адаптера"}
	var next: Quaternion=(last_rotation*initial_sample.inverse()*q.normalized()).normalized()
	return {"valid":true,"translation_valid":false,"transform":Transform3D(Basis(next),last_origin),
		"reading":reading}
