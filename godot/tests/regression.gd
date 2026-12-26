extends SceneTree

var failures := 0

func _initialize() -> void:
	call_deferred("_test")

func _require(test: bool, label: String) -> void:
	if test:
		print("PASS ",label)
	else:
		push_error("FAIL "+label)
		failures+=1

func _test() -> void:
	var k := {"width":480,"height":640,"fx":520.0,"fy":581.0,"cx":213.0,"cy":341.0,"distortion":[.11,-.03,0,0,0]}
	var config := {"device_model":"Synthetic","camera_id":"test","width":480,"height":640,"rotation_cw_deg":90,
		"zoom":1,"focus_mode":4,"stabilization":"requested_off","vendor_distortion":"requested_off"}
	var profile:=CalibrationProfile.make(k,config,{}, "", {}, {}, {})
	_require(CalibrationProfile.valid(profile),"profile schema")
	var copy: Dictionary=JSON.parse_string(JSON.stringify(profile))
	_require(CalibrationProfile.valid(copy) and is_equal_approx(CalibrationProfile.rectified(copy.groups.optics).fx,CalibrationProfile.rectified(k).fx),"JSON round trip")
	copy.schema_version=99
	_require(not CalibrationProfile.valid(copy),"reject unknown schema")
	copy.schema_version=1
	copy.groups.optics.fx=-12
	_require(not CalibrationProfile.valid(copy),"reject nonphysical optics")
	var moved:=config.duplicate()
	moved.camera_id="other"
	_require(not CalibrationProfile.compatible(profile,moved),"reject lens mismatch")
	_require(CalibrationProfile.write_slot("active",profile)==OK,"atomic active write")
	profile.status="accepted"
	_require(CalibrationProfile.write_slot("active",profile)==OK,"atomic active replacement")
	var file := FileAccess.open(CalibrationProfile.STORE.path_join("active.json"),FileAccess.WRITE)
	file.store_string("{")
	file.close()
	_require(CalibrationProfile.read_slot("active").get("status")=="candidate","recover last valid profile")
	var viewport:=SubViewport.new()
	root.add_child(viewport)
	var camera:=Camera3D.new()
	viewport.add_child(camera)
	camera.current=true
	var bind:=SpatialBinding.new()
	_require(bind.bind(camera,viewport,{"hex_width_scene_units":2.0,"hex_width_m":1.0,
		"floor_to_scene":Transform3D.IDENTITY}),"portable scene contract")
	bind.setup_optics(k)
	var pose:={"valid":true,"center_m":[0,1.3,0],"w2c_rotation":[1,0,0,0,-1,0,0,0,-1]}
	_require(bind.apply_optical(pose) and absf(camera.position.y-2.6)<1e-5,"Cn sign and scene units")
	await process_frame
	var max_error:=0.0
	for point in [Vector3(.4,.1,-4),Vector3(-.25,.25,-3),Vector3(1,-.4,-5)]:
		var expected:=Vector2(240+581*point.x/-point.z,320-581*point.y/-point.z)
		var observed:=camera.unproject_position(camera.global_transform*point)
		max_error=maxf(max_error,observed.distance_to(expected))
	_require(max_error<1,"Godot vs rectified OpenCV pinhole max %.6f px"%max_error)
	var position:=camera.position
	_require(not bind.apply_optical({"valid":false}) and camera.position==position,"lost pose freezes position")
	var rect:=SpatialBinding.fit_rect(Vector2(900,600),480,640)
	_require(absf(rect.size.x/rect.size.y-.75)<1e-6 and rect.position.x>0,"letterboxing")
	var logbook:=ExperimentLog.new()
	logbook.begin({"id":"synthetic"})
	logbook.add({"kind":"fit_input","input":{"train":[]}})
	_require(ExperimentLog.decode(logbook.jsonl()).size()==2,"JSONL replay round trip")
	_require(ExperimentLog.decode("bad").is_empty(),"reject malformed replay")
	var bridge:=CalibrationAdapterLink.new()
	bridge.attach(func(_t:int) -> Dictionary:
		return {"clock":"realtime","quaternion_xyzw":[0,0,0,1]})
	bridge.register_reference(Transform3D(Basis.IDENTITY,Vector3(1,2,3)),Quaternion.IDENTITY)
	_require(bridge.predict(1024).transform.origin==Vector3(1,2,3),"adapter-only preserves optical origin")
	var train: Array[Dictionary]=[]
	var control: Array[Dictionary]=[]
	for i in range(90):
		var tt:=float(i)*.08
		var delayed:=tt-.08
		var q:=Quaternion(Vector3.UP,sin(tt*1.1)*.52)*Quaternion(Vector3.RIGHT,sin(tt*1.5)*.49)
		var late:=Quaternion(Vector3.UP,sin(delayed*1.1)*.52)*Quaternion(Vector3.RIGHT,sin(delayed*1.5)*.49)
		train.append({"time":int(tt*1e9),"q":late,"optical":q,"center":Vector3.ZERO})
		var tt2:=tt+1.1
		var d2:=tt2-.08
		var q2:=Quaternion(Vector3.UP,sin(tt2*.8)*.62)*Quaternion(Vector3.RIGHT,sin(tt2*1.7)*.53)
		var l2:=Quaternion(Vector3.UP,sin(d2*.8)*.62)*Quaternion(Vector3.RIGHT,sin(d2*1.7)*.53)
		control.append({"time":int(tt*1e9),"q":l2,"optical":q2,"center":Vector3(tt*.01,0,0)})
	var motion:=MotionEvaluator.evaluate(train,control)
	_require(motion.get("accepted",false) and abs(int(motion.get("lag_ms",0))-80)<=40,"independent synthetic motion offset")
	_require(not MotionEvaluator.evaluate([],[]).accepted,"reject unsynchronised motion")
	viewport.queue_free()
	await process_frame
	quit(0 if failures==0 else 1)
