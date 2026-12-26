class_name ExperimentLog
extends RefCounted

const MAX_ROWS := 1450
const MAX_BYTES := 6 * 1024 * 1024
var rows: Array[Dictionary] = []
var recording := false
var truncated := false
var byte_count := 0

func begin(metadata: Dictionary) -> void:
	rows.clear()
	byte_count = 0
	truncated = false
	recording = true
	add({"kind": "header", "schema_version": 1, "experiment": metadata})

func add(value: Dictionary) -> void:
	if not recording:
		return
	var length := JSON.stringify(value).to_utf8_buffer().size() + 1
	if rows.size() >= MAX_ROWS or byte_count + length > MAX_BYTES:
		recording = false
		truncated = true
		return
	rows.append(value)
	byte_count += length

func jsonl() -> String:
	var lines := PackedStringArray()
	for row in rows:
		lines.append(JSON.stringify(row, "", false, true))
	return "\n".join(lines)+"\n"

func csv() -> String:
	var lines := PackedStringArray(["sensor_ns,arrival_ns,processed_ns,cv_ms,fps,ids,pose_valid,height_m,reprojection_rms_px"])
	for row in rows:
		if row.get("kind") != "frame":
			continue
		var ids := PackedStringArray()
		for m: Dictionary in row.get("markers", []):
			ids.append(str(m.id))
		var pose: Dictionary = row.get("pose",{})
		lines.append(",".join(PackedStringArray([str(row.sensor_ns),str(row.arrival_ns),str(row.processed_ns),
			str(row.cv_ms),str(row.fps),"|".join(ids),str(pose.get("valid", false)),
			str(pose.get("height_m","")),str(pose.get("quality",{}).get("rms_px",""))])))
	return "\n".join(lines)+"\n"

static func decode(text: String) -> Array[Dictionary]:
	var decoded: Array[Dictionary] = []
	if text.to_utf8_buffer().size() > MAX_BYTES:
		return decoded
	for line in text.split("\n",false):
		var value: Variant = CalibrationProfile.parse_json(line)
		if not value is Dictionary or decoded.size() >= MAX_ROWS:
			return []
		var type: Variant = value.get("kind")
		if type not in ["header","frame","fit_input","fit_result","note"]:
			return []
		decoded.append(value)
	if decoded.is_empty() or decoded[0].get("kind") != "header" or decoded[0].get("schema_version") != 1:
		return []
	return decoded
