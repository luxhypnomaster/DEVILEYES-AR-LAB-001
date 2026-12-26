class_name SpatialBinding
extends RefCounted

var camera: Camera3D
var viewport: SubViewport
var scene_anchor := Transform3D.IDENTITY
var scene_units_per_m := 1.0
var enabled := false

func bind(target: Camera3D, target_viewport: SubViewport, descriptor: Dictionary) -> bool:
	if target == null or target_viewport == null:
		return false
	var hex: Variant = descriptor.get("hex_width_scene_units")
	var metres: Variant = descriptor.get("hex_width_m")
	var anchor: Variant = descriptor.get("floor_to_scene")
	if not CalibrationProfile.valid_number(hex) or not CalibrationProfile.valid_number(metres):
		return false
	if hex <= 0 or metres < 0.03 or metres > 100 or not anchor is Transform3D:
		return false
	if not anchor.is_finite() or not anchor.basis.is_equal_approx(anchor.basis.orthonormalized()) or anchor.basis.determinant() < 0.99:
		return false
	camera = target
	viewport = target_viewport
	scene_anchor = anchor
	scene_units_per_m = float(hex) / float(metres)
	enabled = true
	return true

func setup_optics(k: Dictionary) -> void:
	if not enabled or not CalibrationProfile.optics_valid(k):
		return
	var centered := CalibrationProfile.rectified(k)
	viewport.size = Vector2i(int(centered.width),int(centered.height))
	camera.keep_aspect = Camera3D.KEEP_HEIGHT
	camera.set_perspective(rad_to_deg(2 * atan(centered.height / (2 * centered.fy))), 0.03 * scene_units_per_m, 50 * scene_units_per_m)

static func optical_transform(pose: Dictionary) -> Transform3D:
	var r: Array = pose.w2c_rotation
	var c: Array = pose.center_m
	var basis := Basis(Vector3(r[0],r[1],r[2]),-Vector3(r[3],r[4],r[5]),-Vector3(r[6],r[7],r[8]))
	return Transform3D(basis,Vector3(c[0],c[1],c[2]))

func apply_optical(pose: Dictionary) -> bool:
	if not enabled or not pose.get("valid",false):
		return false
	return apply_transform(optical_transform(pose))

func apply_transform(camera_in_metres: Transform3D) -> bool:
	if not enabled or not camera_in_metres.is_finite():
		return false
	camera.global_transform = scene_anchor * Transform3D(camera_in_metres.basis,camera_in_metres.origin * scene_units_per_m)
	return true

func unbind() -> void:
	enabled = false
	camera = null
	viewport = null

static func fit_rect(target: Vector2, width: float, height: float) -> Rect2:
	var image := Vector2(width,height)
	var fitted := image * minf(target.x / width,target.y / height)
	return Rect2((target-fitted)*0.5,fitted)
