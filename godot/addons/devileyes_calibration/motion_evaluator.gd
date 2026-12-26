class_name MotionEvaluator
extends RefCounted

const OFFSETS := [-160, -120, -80, -40, 0, 40, 80, 120, 160]

static func samples(rows: Array[Dictionary], series: String) -> Array[Dictionary]:
	var selected: Array[Dictionary] = []
	for row in rows:
		if row.get("kind") != "frame" or row.get("motion_series") != series:
			continue
		var reading: Variant = row.get("orientation")
		var pose: Dictionary = row.get("pose",{})
		if not reading is Dictionary or not row.get("clock_valid",false) or not pose.get("valid",false):
			continue
		var q: Array = reading.quaternion_xyzw
		var time := int(row.sensor_ns)
		if not selected.is_empty() and time <= selected[-1].time:
			continue
		selected.append({"time":time,"q":Quaternion(q[0],q[1],q[2],q[3]).normalized(),
			"optical":SpatialBinding.optical_transform(pose).basis.get_rotation_quaternion().normalized(),
			"center":SpatialBinding.optical_transform(pose).origin,
			"markers":row.get("markers",[])})
	return selected

static func evaluate(train: Array[Dictionary], control: Array[Dictionary], geometry := {}, optics := {}) -> Dictionary:
	if train.size() < 24 or control.size() < 20:
		return {"accepted":false,"reason":"Нужны две отдельные серии синхронных поворотов"}
	if not _varied(train) or not _varied(control):
		return {"accepted":false,"reason":"Требуются повороты вокруг разных осей в обеих сериях"}
	var best_angle := INF
	var best_q := Quaternion.IDENTITY
	var best_offset := 0
	var by_offset: Dictionary = {}
	var baseline_train := _score(train,Quaternion.IDENTITY,0)
	for offset: int in OFFSETS:
		if abs(offset) > 160:
			continue
		var q := Quaternion.IDENTITY
		var score := _score(train,q,offset)
		for step: float in [0.12,0.06,0.03,0.015]:
			for axis: Vector3 in [Vector3.RIGHT,Vector3.UP,Vector3.BACK]:
				for sign_value: int in [-1,1]:
					var trial := (q * Quaternion(axis,sign_value*step)).normalized()
					if trial.angle_to(Quaternion.IDENTITY) > 0.52:
						continue
					var loss := _score(train,trial,offset)
					if loss < score:
						q = trial
						score = loss
		by_offset[offset] = score
		if score < best_angle:
			best_angle = score
			best_offset = offset
			best_q = q
	var before := _errors(control,Quaternion.IDENTITY,0)
	var after := _errors(control,best_q,best_offset)
	if before.is_empty() or after.is_empty() or not is_finite(baseline_train):
		return {"accepted":false,"reason":"Недостаточно временных соответствий"}
	var unshifted := _score(control,best_q,0)
	var shifted := _score(control,best_q,best_offset)
	var lag_observed: bool = abs(best_offset) < 160 and best_offset != 0 and shifted + deg_to_rad(0.25) < unshifted
	var accepted: bool = after.rms_deg <= before.rms_deg + 0.2 and after.p95_deg <= before.p95_deg + 0.4
	if not lag_observed and best_offset != 0:
		accepted = false
	var displacement := Vector3.ZERO
	var origin: Vector3 = control[0].center
	for sample in control:
		var delta: Vector3 = sample.center - origin
		if delta.length() > displacement.length():
			displacement = delta
	return {"accepted":accepted,"reason":"Контрольная серия поворотов" if accepted else "Поправка не подтверждена контрольной серией",
		"clock":"Camera2 REALTIME", "step_ms":40, "lag_ms":best_offset if accepted and lag_observed else null,
		"trial_offset_ms":best_offset,"axis_correction_xyzw":[best_q.x,best_q.y,best_q.z,best_q.w] if accepted else null,
		"before":before,"after":after,"max_translation_m":displacement.length(),"train_count":train.size(),
		"validation_count":control.size(),
		"pixel_validation":_screen_errors(control,geometry,optics,best_q,best_offset)}

static func _varied(series: Array[Dictionary]) -> bool:
	var start: Quaternion = series[0].optical
	var axis := Vector3.ZERO
	for record in series:
		var relative: Quaternion = (start.inverse() * record.optical).normalized()
		var angle: float = relative.angle_to(Quaternion.IDENTITY)
		if angle < 0.22:
			continue
		var next_axis: Vector3 = relative.get_axis()
		if axis == Vector3.ZERO:
			axis = next_axis
		elif absf(axis.dot(next_axis)) < 0.85:
			return true
	return false

static func _sample(series: Array[Dictionary], t: int, j: int) -> Variant:
	if t < series[0].time or t > series[-1].time:
		return null
	while j > 0 and series[j].time > t:
		j -= 1
	while j + 1 < series.size() and series[j+1].time < t:
		j += 1
	if j + 1 >= series.size() or series[j+1].time-series[j].time > 230_000_000:
		return null
	var a: Quaternion = series[j].q
	var b: Quaternion = series[j+1].q
	return a.slerp(b, float(t-series[j].time)/float(series[j+1].time-series[j].time))

static func _angular(series: Array[Dictionary], axes: Quaternion, offset: int) -> Array[float]:
	var result: Array[float] = []
	var reference: Variant = null
	var shift := offset*1_000_000
	for j in range(series.size()):
		# Use common interior samples for all offsets.
		var sample := series[j]
		if sample.time < series[0].time + 160_000_000 or sample.time > series[-1].time - 160_000_000:
			continue
		var adapter: Variant = _sample(series,sample.time+shift,j)
		if not adapter is Quaternion:
			continue
		if reference == null:
			reference = (sample.optical * (adapter * axes).inverse()).normalized()
			continue
		var predicted: Quaternion = (reference * adapter * axes).normalized()
		result.append(predicted.angle_to(sample.optical))
	return result

static func _score(series: Array[Dictionary], axes: Quaternion, offset: int) -> float:
	var errors := _angular(series,axes,offset)
	if errors.size() < 12:
		return INF
	var loss := 0.0
	for e in errors:
		var threshold := deg_to_rad(4)
		loss += e*e if e <= threshold else threshold*(2*e-threshold)
	return loss / errors.size()

static func _errors(series: Array[Dictionary], axes: Quaternion, offset: int) -> Dictionary:
	var all := _angular(series,axes,offset)
	if all.size() < 12:
		return {}
	all.sort()
	var sq := 0.0
	for e in all:
		sq += e*e
	return {"rms_deg":rad_to_deg(sqrt(sq/all.size())),"median_deg":rad_to_deg(all[all.size()/2]),
		"p95_deg":rad_to_deg(all[ceili(all.size()*.95)-1]),"count":all.size()}

static func _screen_errors(series: Array[Dictionary], geometry: Dictionary, optics: Dictionary, axes: Quaternion, offset: int) -> Dictionary:
	if not CalibrationProfile.optics_valid(optics) or not geometry.has("floor_id"):
		return {"valid":false,"reason":"Требуется оптика и измеренная карта"}
	var fixed_origin: Vector3=series[0].center
	var markers: Dictionary=geometry.get("measured_map",{}).duplicate(true)
	var side: float=geometry.get("floor_side_m",.15)*.5
	markers[str(geometry.floor_id)]=[-side,0,-side,side,0,-side,side,0,side,-side,0,side]
	var reference: Variant = null
	var near: Array[float]=[]
	var far: Array[float]=[]
	for j in range(series.size()):
		var record: Dictionary=series[j]
		var q: Variant=_sample(series,record.time+offset*1_000_000,j)
		if not q is Quaternion:
			continue
		if reference == null:
			reference=(record.optical*(q*axes).inverse()).normalized()
		var predicted: Quaternion=(reference*q*axes).normalized()
		var inverse := Basis(predicted.inverse())
		for marker: Dictionary in record.get("markers",[]):
			var map_key:=str(int(marker.id))
			if not markers.has(map_key):
				continue
			var positions: Array=markers[map_key]
			for i in range(4):
				var corner := Vector3(positions[3*i],positions[3*i+1],positions[3*i+2])
				var delta:=corner-fixed_origin
				var camera:=inverse*delta
				if camera.z>=-.03:
					continue
				var uv:=_distort(Vector2(camera.x/-camera.z,camera.y/camera.z),optics)
				var true_uv:=Vector2(marker.corners[2*i],marker.corners[2*i+1])
				var pixels:=uv.distance_to(true_uv)
				if delta.length()<1.5:
					near.append(pixels)
				else:
					far.append(pixels)
	return {"valid":not near.is_empty() or not far.is_empty(),"source":"fixed-centre adapter prediction",
		"near_lt_1_5_m":_pixel_summary(near),"far_gte_1_5_m":_pixel_summary(far)}

static func _distort(n: Vector2,k: Dictionary) -> Vector2:
	var d: Array=k.distortion
	var r:=n.length_squared()
	var radial: float=1+d[0]*r+d[1]*r*r+d[4]*r*r*r
	var x: float=n.x*radial+2*d[2]*n.x*n.y+d[3]*(r+2*n.x*n.x)
	var y: float=n.y*radial+d[2]*(r+2*n.y*n.y)+2*d[3]*n.x*n.y
	return Vector2(k.fx*x+k.cx,k.fy*y+k.cy)

static func _pixel_summary(values: Array[float]) -> Variant:
	if values.is_empty():
		return null
	values.sort()
	var sq:=0.0
	for v in values:
		sq+=v*v
	return {"rms_px":sqrt(sq/values.size()),"median_px":values[values.size()/2],
		"p95_px":values[ceili(values.size()*.95)-1],"count":values.size()}
