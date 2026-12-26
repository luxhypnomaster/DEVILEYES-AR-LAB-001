class_name CalibrationProfile
extends RefCounted

const SCHEMA := 1
const STORE := "user://arlab_profiles"
const COORDINATES := "world right-handed Y-up; OpenCV camera X-right Y-down Z-forward; quaternion XYZW"
const CAMERA_KEYS := ["device_model", "camera_id", "width", "height", "rotation_cw_deg", "zoom", "focus_mode", "stabilization", "vendor_distortion"]

static func parse_json(text: String) -> Variant:
	var parser := JSON.new()
	if parser.parse(text) != OK:
		return null
	return parser.data

static func valid_number(value: Variant) -> bool:
	return (value is float or value is int) and is_finite(float(value))

static func optics_valid(k: Variant) -> bool:
	if not k is Dictionary:
		return false
	for key in ["width", "height", "fx", "fy", "cx", "cy"]:
		if not valid_number(k.get(key)):
			return false
	var w: float = k.width
	var h: float = k.height
	var span := maxf(w, h)
	if w < 100 or h < 100 or span > 4096 or w != floorf(w) or h != floorf(h):
		return false
	if k.fx < span * 0.25 or k.fy < span * 0.25 or k.fx > span * 5 or k.fy > span * 5:
		return false
	if k.fx / k.fy <= 0.7 or k.fx / k.fy >= 1.4:
		return false
	if k.cx <= w * 0.15 or k.cx >= w * 0.85 or k.cy <= h * 0.15 or k.cy >= h * 0.85:
		return false
	var distortion: Variant = k.get("distortion")
	if not distortion is Array or distortion.size() != 5:
		return false
	for value: Variant in distortion:
		if not valid_number(value) or absf(value) > 1.5:
			return false
	return true

static func compatible(profile: Dictionary, camera: Dictionary) -> bool:
	var a: Variant = profile.get("capture_config")
	if not a is Dictionary or camera.is_empty():
		return false
	for key in CAMERA_KEYS:
		if not a.has(key) or not camera.has(key) or a[key] != camera[key]:
			return false
	for key in ["physical_id", "active_crop"]:
		if a.get(key) != camera.get(key):
			return false
	return true

static func valid(p: Variant) -> bool:
	if not p is Dictionary or p.get("schema_version") != SCHEMA or not p.get("profile_id") is String:
		return false
	var groups: Variant = p.get("groups")
	var config: Variant = p.get("capture_config")
	if not groups is Dictionary or not config is Dictionary or not optics_valid(groups.get("optics")):
		return false
	for key in CAMERA_KEYS:
		if not config.has(key):
			return false
	var k: Dictionary = groups.optics
	return config.width == k.width and config.height == k.height

static func rectified(k: Dictionary) -> Dictionary:
	var f := maxf(k.fx, k.fy)
	return {"width": k.width, "height": k.height, "fx": f, "fy": f,
		"cx": k.width * 0.5, "cy": k.height * 0.5, "distortion": [0, 0, 0, 0, 0]}

static func fov(k: Dictionary) -> Vector2:
	return Vector2(atan(k.cx / k.fx) + atan((k.width - k.cx) / k.fx),
		atan(k.cy / k.fy) + atan((k.height - k.cy) / k.fy))

static func make(k: Dictionary, capture: Dictionary, solved: Dictionary, parent: String, observer: Dictionary, spatial: Dictionary, motion: Dictionary) -> Dictionary:
	var corrected := rectified(k)
	var angles := fov(corrected)
	return {
		"schema_version": SCHEMA, "app_version": "1.0.0-lab",
		"adapter_version": "android-game-rotation-vector/v1",
		"profile_id": "%d-%d" % [Time.get_unix_time_from_system(), Time.get_ticks_usec()],
		"parent_profile_id": parent if not parent.is_empty() else null,
		"utc": Time.get_datetime_string_from_system(true, false) + "Z",
		"status": "candidate", "units": {"length": "m", "angle": "rad", "image": "px", "timestamp": "ns_decimal_string"},
		"coordinate_convention": COORDINATES,
		"device_model": capture.get("device_model"), "camera_id": capture.get("camera_id"),
		"capture_config": capture.duplicate(true),
		"groups": {"optics": k.duplicate(true), "observer": observer, "spatial": spatial,
			"projection": {"rectified_K": corrected, "fov_x_rad": angles.x, "fov_y_rad": angles.y,
				"near_m": 0.03, "far_m": 50.0, "display": "portrait_centered_aspect_fit"},
			"adapter_motion": motion},
		"quality": solved.duplicate(true),
		"provenance": {"optics": {"source": "calculated", "valid": true, "model": "Brown-Conrady k1,k2,p1,p2,k3"},
			"spatial_origin": {"source": "user", "valid": true, "portable": false},
			"time_offset": {"source": "calculated", "valid": motion.get("accepted", false)}}
	}

static func read_slot(slot: String) -> Dictionary:
	if slot not in ["active", "candidate", "baseline"]:
		return {}
	var base := STORE.path_join(slot + ".json")
	for path in [base, base + ".bak"]:
		if not FileAccess.file_exists(path):
			continue
		var candidate: Variant = parse_json(FileAccess.get_file_as_string(path))
		if valid(candidate):
			return candidate
	return {}

static func write_slot(slot: String, p: Dictionary) -> Error:
	if slot not in ["active", "candidate", "baseline"] or not valid(p):
		return ERR_INVALID_DATA
	var path := STORE.path_join(slot + ".json")
	var base := ProjectSettings.globalize_path(path)
	var mkdir := DirAccess.make_dir_recursive_absolute(ProjectSettings.globalize_path(STORE))
	if mkdir != OK and mkdir != ERR_ALREADY_EXISTS:
		return mkdir
	var stream := FileAccess.open(path + ".tmp", FileAccess.WRITE)
	if stream == null:
		return FileAccess.get_open_error()
	stream.store_string(JSON.stringify(p, "  ", false, true))
	stream.flush()
	var write_error := stream.get_error()
	stream.close()
	if write_error != OK:
		return write_error
	if FileAccess.file_exists(path):
		var old: Variant = parse_json(FileAccess.get_file_as_string(path))
		if valid(old):
			var backup_status := DirAccess.rename_absolute(base, base + ".bak")
			if backup_status != OK:
				return backup_status
	return DirAccess.rename_absolute(base + ".tmp", base)

static func report(p: Dictionary) -> String:
	var k: Dictionary = p.groups.optics
	return "DEVILEYES AR LAB 001\nПрофиль %s (%s)\nУстройство %s / камера %s\nКадр %d × %d px\nK: fx %.4f, fy %.4f, cx %.4f, cy %.4f px\nКачество:\n%s\n" % [
		p.profile_id, p.status, p.device_model, p.camera_id, k.width, k.height, k.fx, k.fy, k.cx, k.cy,
		JSON.stringify(p.quality, "  ")]
