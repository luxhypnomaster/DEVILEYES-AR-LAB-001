extends Control

const Finder = preload("res://scenes/finder.gd")
const ACCENT := Color("#73e5c4")
const TEXT := Color("#e8f0f3")

@export var reference_space: PackedScene
@export var reference_hex_units := 1.0
@export var reference_floor_to_scene := Transform3D.IDENTITY
var plugin: Object
var finder: Control
var status_label: Label
var metrics_label: Label
var optics_label: Label
var panel: VBoxContainer
var tabs: Dictionary
var size_box: SpinBox
var marker_box: SpinBox
var floor_box: SpinBox
var hex_box: SpinBox
var height_box: SpinBox
var map_box: TextEdit
var notes_box: TextEdit
var mode: OptionButton
var source: OptionButton
var profile_group: OptionButton
var view: SubViewport
var camera: Camera3D
var guides: MeshInstance3D
var binding := SpatialBinding.new()
var logbook := ExperimentLog.new()
var latest := {}
var active := {}
var baseline := {}
var candidate := {}
var solved := {}
var capture_config := {}
var series_camera := {}
var last_fit_input := {}
var map := {}
var motion := {}
var motion_worker: Thread
var sizes := {}
var train: Array = []
var validation: Array = []
var cv_times: Array[float] = []
var preview_texture: ImageTexture
var started := false
var collecting_fit := false
var apply_choice := 0
var motion_series := "train"
var adapter_anchor := Quaternion.IDENTITY
var optical_anchor := Quaternion.IDENTITY
var anchor_set := false
var measured_space := "floor"
var file_kind := ""
var startup_notice := ""
var last_render_us := 0
var active_experiment := "EXP-01"

func _ready() -> void:
	plugin = Engine.get_singleton("DevileyesCalibration") if Engine.has_singleton("DevileyesCalibration") else null
	active = CalibrationProfile.read_slot("active")
	candidate = CalibrationProfile.read_slot("candidate")
	baseline = CalibrationProfile.read_slot("baseline")
	_make_scene()
	_build_ui()
	_select_tab("Автокалибровка")
	_show_state()
	print("AR_LAB_READY android=%s plugin=%s" % [OS.has_feature("android"), plugin != null])

func _make_scene() -> void:
	view = SubViewport.new()
	view.size = Vector2i(480,640)
	view.transparent_bg = true
	view.own_world_3d = true
	view.render_target_update_mode = SubViewport.UPDATE_ALWAYS
	add_child(view)
	var world := Node3D.new()
	view.add_child(world)
	if reference_space != null:
		world.add_child(reference_space.instantiate())
	camera = Camera3D.new()
	world.add_child(camera)
	camera.position = Vector3(1.7,1.8,2.4)
	camera.look_at(Vector3.ZERO)
	camera.current = true
	guides = MeshInstance3D.new()
	world.add_child(guides)
	_update_guides(1.0)

func _update_guides(metres: float) -> void:
	if DisplayServer.get_name() == "headless":
		return
	var mesh := ImmediateMesh.new()
	var mat := StandardMaterial3D.new()
	mat.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
	mat.vertex_color_use_as_albedo = true
	mesh.surface_begin(Mesh.PRIMITIVE_LINES,mat)
	_line(mesh,Vector3.ZERO,Vector3.RIGHT,Color("#f18e78"))
	_line(mesh,Vector3.ZERO,Vector3.UP,Color("#88edb9"))
	_line(mesh,Vector3.ZERO,Vector3.BACK,Color("#88b8ff"))
	var width: float = reference_hex_units if reference_space != null else metres
	_line(mesh,Vector3(-width/2,0.008,0),Vector3(width/2,0.008,0),Color("#ffe49d"))
	for x in [-1,1]:
		var origin := Vector3(x*width/2,0.008,0)
		_line(mesh,origin+Vector3(0,0,-0.10),origin+Vector3(0,0,0.10),Color("#ffe49d"))
	var edge := width/2
	var corners := [Vector3(-edge,0,-edge),Vector3(edge,0,-edge),Vector3(edge,0,edge),Vector3(-edge,0,edge)]
	for i in range(4):
		_line(mesh,corners[i],corners[(i+1)%4],Color("#6cd7db"))
	mesh.surface_end()
	guides.mesh = mesh
	guides.transform = reference_floor_to_scene

func _line(mesh: ImmediateMesh,a: Vector3,b: Vector3,tint: Color) -> void:
	mesh.surface_set_color(tint)
	mesh.surface_add_vertex(a)
	mesh.surface_set_color(tint)
	mesh.surface_add_vertex(b)

func _build_ui() -> void:
	var margin := MarginContainer.new()
	margin.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	for side in ["top","bottom","left","right"]:
		margin.add_theme_constant_override("margin_"+side,14)
	add_child(margin)
	var column := VBoxContainer.new()
	column.add_theme_constant_override("separation",7)
	margin.add_child(column)
	var title := Label.new()
	title.text = "DEVILEYES AR LAB 001"
	title.add_theme_font_size_override("font_size",24)
	title.add_theme_color_override("font_color",ACCENT)
	column.add_child(title)
	var top := HBoxContainer.new()
	column.add_child(top)
	_button(top,"Открыть камеру",_start)
	_button(top,"Закрыть",_stop)
	mode = OptionButton.new()
	for name in ["Камера","Модель","Совмещение","Измерение"]:
		mode.add_item(name)
	mode.select(3)
	mode.item_selected.connect(func(id: int) -> void: finder.mode=id;finder.queue_redraw())
	top.add_child(mode)
	finder = Finder.new()
	finder.custom_minimum_size = Vector2(0,285)
	finder.size_flags_vertical = Control.SIZE_EXPAND_FILL
	finder.virtual = view.get_texture()
	column.add_child(finder)
	status_label = _label(column,"Камера выключена")
	status_label.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	status_label.add_theme_color_override("font_color",ACCENT)
	metrics_label = _label(column,"")
	metrics_label.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	var nav := HBoxContainer.new()
	column.add_child(nav)
	for label in ["Автокалибровка","Наблюдение","Профили","Эксперименты"]:
		_button(nav,label,_select_tab.bind(label))
	var scroll := ScrollContainer.new()
	scroll.custom_minimum_size.y=277
	scroll.horizontal_scroll_mode=ScrollContainer.SCROLL_MODE_DISABLED
	column.add_child(scroll)
	panel = VBoxContainer.new()
	panel.size_flags_horizontal=Control.SIZE_EXPAND_FILL
	panel.add_theme_constant_override("separation",6)
	scroll.add_child(panel)
	for name in ["Автокалибровка","Наблюдение","Профили","Эксперименты"]:
		var page := VBoxContainer.new()
		page.add_theme_constant_override("separation",5)
		panel.add_child(page)
		tabs[name]=page
	var auto: VBoxContainer=tabs["Автокалибровка"]
	_label(auto,"1. Измерьте чёрную рамку. Затем снимайте лист по центру и краям, с разных расстояний и под наклоном.")
	var setting := HBoxContainer.new()
	auto.add_child(setting)
	_label(setting,"ID / сторона, м")
	marker_box=_spin(setting,0,8,1,4)
	size_box=_spin(setting,.025,.8,.001,.15)
	_button(setting,"Запомнить",_set_marker_size)
	var shots := HBoxContainer.new()
	auto.add_child(shots)
	_button(shots,"Кадр обучения",_capture.bind(false))
	_button(shots,"Кадр контроля",_capture.bind(true))
	_button(shots,"Очистить",_reset_samples)
	optics_label=_label(auto,"Обучение 0/15 · отдельный контроль 0/5")
	_label(auto,"2. Смените положение для отдельной контрольной серии. Запустите расчёт, затем сравните A/B.")
	var compute := HBoxContainer.new()
	auto.add_child(compute)
	_button(compute,"Рассчитать",_fit)
	_button(compute,"Отменить расчёт",func() -> void:
		if plugin != null:
			plugin.cancel_optimization())
	_label(auto,"3. Положите опорный репер на пол. Проверьте высоту и физический размер в «Наблюдении».")

	var observation: VBoxContainer=tabs["Наблюдение"]
	var spatial := HBoxContainer.new()
	observation.add_child(spatial)
	_label(spatial,"ID пола")
	floor_box=_spin(spatial,0,8,1,4)
	_label(spatial,"Ширина, м")
	hex_box=_spin(spatial,.03,100,.01,1)
	var height := HBoxContainer.new()
	observation.add_child(height)
	_label(height,"Высота рулеткой, м")
	height_box=_spin(height,0,4,.01,0)
	var spaces := OptionButton.new()
	spaces.add_item("Пол")
	spaces.add_item("Стол")
	spaces.item_selected.connect(func(i: int) -> void:
		measured_space="floor" if i==0 else "table"
		_configure())
	height.add_child(spaces)
	_button(height,"Применить геометрию",_apply_map)
	_label(observation,"Карта: JSON с ID и 12 числами углов TL/TR/BR/BL в метрах. Половой репер задаётся отдельно.")
	map_box=TextEdit.new()
	map_box.text="{}"
	map_box.custom_minimum_size.y=67
	observation.add_child(map_box)
	var overlay := HBoxContainer.new()
	observation.add_child(overlay)
	_label(overlay,"Виртуальный слой")
	var slider := HSlider.new()
	slider.min_value=0
	slider.max_value=100
	slider.value=55
	slider.size_flags_horizontal=Control.SIZE_EXPAND_FILL
	slider.value_changed.connect(func(value: float) -> void: finder.opacity=value/100.0;finder.queue_redraw())
	overlay.add_child(slider)
	source=OptionButton.new()
	source.add_item("Оптическая поза")
	source.add_item("Адаптер, позиция заморожена")
	source.item_selected.connect(func(_i: int) -> void: anchor_set=false)
	observation.add_child(source)

	var profiles: VBoxContainer=tabs["Профили"]
	_label(profiles,"A/B использует один источник кадров. Принятие записывает отдельный активный профиль.")
	var ab := HBoxContainer.new()
	profiles.add_child(ab)
	_button(ab,"Активный",_preview.bind(0))
	_button(ab,"A · исходный",_preview.bind(1))
	_button(ab,"B · кандидат",_preview.bind(2))
	var accept := HBoxContainer.new()
	profiles.add_child(accept)
	_button(accept,"Принять B",_accept)
	_button(accept,"Отклонить B",_reject)
	_button(accept,"Откатить",_rollback)
	var exchange := HBoxContainer.new()
	profiles.add_child(exchange)
	_button(exchange,"Импорт JSON",_import.bind("profile"))
	_button(exchange,"Экспорт JSON",_export_profile.bind(false))
	_button(exchange,"Отчёт TXT",_export_profile.bind(true))
	var group_actions := HBoxContainer.new()
	profiles.add_child(group_actions)
	profile_group=OptionButton.new()
	for group in ["optics","observer","spatial","adapter_motion"]:
		profile_group.add_item(group)
	group_actions.add_child(profile_group)
	_button(group_actions,"Экспорт группы",_export_group)
	_button(group_actions,"Legacy CFG",_import.bind("legacy"))
	_label(profiles,"Импорт сохраняет кандидата. Для применения требуется совпадение устройства, объектива и режима захвата.")

	var experiments: VBoxContainer=tabs["Эксперименты"]
	var experiment := OptionButton.new()
	for i in range(1,8):
		experiment.add_item("EXP-%02d" % i)
	experiment.item_selected.connect(func(i: int) -> void: active_experiment="EXP-%02d" % (i+1))
	experiments.add_child(experiment)
	notes_box=TextEdit.new()
	notes_box.placeholder_text="Условия, направление движения, измеренные расстояния"
	notes_box.custom_minimum_size.y=65
	experiments.add_child(notes_box)
	var record := HBoxContainer.new()
	experiments.add_child(record)
	_button(record,"Записать",_record)
	_button(record,"Стоп",_end_record)
	_button(record,"Этап контроля",func() -> void: motion_series="control";_message("Новая серия: контрольные движения"))
	var export := HBoxContainer.new()
	experiments.add_child(export)
	_button(export,"Динамика",_evaluate_motion)
	_button(export,"JSONL",func() -> void: _export("experiment.jsonl","application/x-ndjson",logbook.jsonl()))
	_button(export,"CSV",func() -> void: _export("experiment.csv","text/csv",logbook.csv()))
	_button(export,"Повтор JSONL",_import.bind("replay"))
	_label(experiments,"Записываются координаты и метрики. Экспорт JSONL включает вход решателя для повторного расчёта.")

func _label(parent: Control, content: String) -> Label:
	var item := Label.new()
	item.text=content
	item.autowrap_mode=TextServer.AUTOWRAP_WORD_SMART
	item.add_theme_color_override("font_color",TEXT)
	parent.add_child(item)
	return item

func _button(parent: Control, content: String, action: Callable) -> void:
	var button := Button.new()
	button.text=content
	button.custom_minimum_size.y=40
	button.size_flags_horizontal=Control.SIZE_EXPAND_FILL
	button.add_theme_font_size_override("font_size",14)
	button.pressed.connect(action)
	parent.add_child(button)

func _spin(parent: Control, minimum: float, maximum: float, step: float, value: float) -> SpinBox:
	var input := SpinBox.new()
	input.min_value=minimum
	input.max_value=maximum
	input.step=step
	input.value=value
	parent.add_child(input)
	return input

func _select_tab(label: String) -> void:
	for key: String in tabs:
		tabs[key].visible=key==label

func _start() -> void:
	if plugin == null:
		_message("Захват доступен в Android APK. Сцена и просмотр профилей доступны на компьютере.")
		return
	started=true
	capture_config={}
	latest={}
	anchor_set=false
	startup_notice=""
	cv_times.clear()
	plugin.start_camera()

func _stop() -> void:
	started=false
	latest={}
	finder.real=null
	finder.markers=[]
	finder.pose={}
	finder.queue_redraw()
	if plugin != null:
		plugin.stop_camera()
	_message("Камера выключена")

func _message(message: String) -> void:
	startup_notice=message
	status_label.text=message

func _set_marker_size() -> void:
	sizes[int(marker_box.value)]=size_box.value
	_configure()
	_message("ID %d: измеренная сторона %.3f м" % [marker_box.value,size_box.value])

func _current_optics() -> Variant:
	var p := active
	if apply_choice == 1:
		if not baseline.is_empty() and CalibrationProfile.compatible(baseline,capture_config):
			return baseline.groups.optics
		return solved.get("baseline") if last_fit_input.get("capture_config") == capture_config else null
	if apply_choice == 2:
		p=candidate
	if CalibrationProfile.compatible(p,capture_config):
		return p.groups.optics
	return null

func _spatial() -> Dictionary:
	return {"mode_id":measured_space,"floor_id":int(floor_box.value),"floor_side_m":sizes.get(int(floor_box.value),.15),
		"hex_width_m":hex_box.value,
		"hex_width_scene_units":reference_hex_units if reference_space != null else hex_box.value,
		"units_per_m":reference_hex_units/hex_box.value if reference_space != null else 1.0,
		"measured_map":map.duplicate(true)}

func _configure() -> String:
	var k: Variant = _current_optics()
	var spatial := _spatial()
	binding.bind(camera,view,{"hex_width_scene_units":spatial.hex_width_scene_units,"hex_width_m":spatial.hex_width_m,
		"floor_to_scene":reference_floor_to_scene})
	if k is Dictionary:
		binding.setup_optics(k)
	_update_guides(hex_box.value)
	anchor_set=false
	if plugin == null:
		return ""
	return plugin.configure(JSON.stringify({"optics":k,"map":map,"floor_id":int(floor_box.value),
		"floor_side_m":sizes.get(int(floor_box.value),.15)}))

func _apply_map() -> void:
	var value: Variant = JSON.parse_string(map_box.text)
	if not value is Dictionary:
		_message("Ожидается объект JSON с углами измеренной карты")
		return
	var old := map
	map=value
	var err := _configure()
	if not err.is_empty():
		map=old
		_configure()
		_message(err)
		return
	_message("Геометрия %s · %.3f ед./м" % [measured_space,_spatial().units_per_m])

func _capture(control: bool) -> void:
	if not started or latest.is_empty() or Time.get_ticks_usec()-last_render_us > 600000:
		_message("Дождитесь свежего кадра с репером")
		return
	var selected_id := int(marker_box.value)
	if not sizes.has(selected_id):
		_message("Подтвердите измеренную сторону ID %d кнопкой «Запомнить»" % selected_id)
		return
	var matching: Dictionary = {}
	for marker: Dictionary in latest.get("markers",[]):
		if marker.id == int(marker_box.value):
			matching=marker
			break
	if matching.is_empty() or matching.min_edge_px < 22:
		_message("Репер ID %d должен быть целиком в кадре и достаточно крупным" % marker_box.value)
		return
	if series_camera.is_empty():
		series_camera=capture_config.duplicate(true)
	if series_camera != capture_config:
		_message("Конфигурация камеры изменилась. Начните новый сбор")
		return
	var collection := validation if control else train
	if collection.size() >= 60:
		_message("Лимит серии 60 кадров")
		return
	for prev: Dictionary in collection:
		if prev.sensor_ns == latest.sensor_ns:
			_message("Этот кадр уже сохранён")
			return
	var sample := {"corners":matching.corners,"side_m":sizes[selected_id],
		"id":int(marker_box.value),"sensor_ns":latest.sensor_ns}
	collection.append(sample)
	_show_state()

func _reset_samples() -> void:
	train.clear()
	validation.clear()
	series_camera={}
	_show_state()

func _fit() -> void:
	if plugin == null or capture_config.is_empty():
		_message("Для расчёта требуется Android и открытая камера либо записанный JSONL")
		return
	if train.size()<15 or validation.size()<5:
		_message("Соберите минимум 15 обучающих и 5 отдельных контрольных кадров")
		return
	var training_times := {}
	for item: Dictionary in train:
		training_times[item.sensor_ns]=true
	for item: Dictionary in validation:
		if training_times.has(item.sensor_ns):
			_message("Один кадр попал в обе серии. Повторите контроль отдельно")
			return
	last_fit_input={"width":capture_config.width,"height":capture_config.height,
		"train":train.duplicate(true),"validation":validation.duplicate(true),"capture_config":capture_config.duplicate(true)}
	if CalibrationProfile.compatible(active,capture_config):
		last_fit_input.baseline=active.groups.optics
		last_fit_input.prior_source="active"
	else:
		var metadata_prior := _metadata_prior()
		if not metadata_prior.is_empty():
			last_fit_input.baseline=metadata_prior
			last_fit_input.prior_source="camera2_estimate"
	_run_fit()

func _metadata_prior() -> Dictionary:
	# Active-array coordinates and a matching full-frame aspect ratio are required.
	var intrinsics: Variant = capture_config.get("intrinsics_sensor")
	var crop: Variant = capture_config.get("active_crop")
	if not intrinsics is Array or intrinsics.size()<4 or not crop is Array or crop.size()!=4:
		return {}
	if capture_config.get("vendor_distortion")!="requested_off":
		return {}
	for i in range(4):
		if not CalibrationProfile.valid_number(intrinsics[i]):
			return {}
	var sw: float = capture_config.sensor_width
	var sh: float = capture_config.sensor_height
	if crop[2]<=crop[0] or crop[3]<=crop[1]:
		return {}
	var sx: float = sw/(crop[2]-crop[0])
	var sy: float = sh/(crop[3]-crop[1])
	if absf(sx/sy-1)>.02:
		return {}
	var k := {"width":capture_config.width,"height":capture_config.height,
		"fx":intrinsics[0]*sx,"fy":intrinsics[1]*sy,"cx":(intrinsics[2]-crop[0])*sx,
		"cy":(intrinsics[3]-crop[1])*sy,"distortion":[0,0,0,0,0]}
	var initial:=Vector4(k.fx,k.fy,k.cx,k.cy)
	match int(capture_config.rotation_cw_deg)%360:
		90:
			k.fx=initial.y
			k.fy=initial.x
			k.cx=sh-1-initial.w
			k.cy=initial.z
		180:
			k.cx=sw-1-initial.z
			k.cy=sh-1-initial.w
		270:
			k.fx=initial.y
			k.fy=initial.x
			k.cx=initial.w
			k.cy=sw-1-initial.z
	return k if CalibrationProfile.optics_valid(k) else {}

func _run_fit() -> void:
	if plugin == null or not plugin.optimize(JSON.stringify(last_fit_input)):
		_message("Решатель недоступен или уже работает")
		return
	collecting_fit=true
	logbook.add({"kind":"fit_input","input":last_fit_input})
	_message("OpenCV рассчитывает оптику и контрольно проверяет результат")

func _finish_fit(result: Dictionary) -> void:
	collecting_fit=false
	result["prior_source"]=last_fit_input.get("prior_source","generic_seed")
	if result.has("error"):
		_message(result.error)
		return
	solved=result
	logbook.add({"kind":"fit_result","result":result})
	if not result.get("accepted",false):
		_message("%s · RMS %.2f → %.2f px" % [result.reason,result.before.rms_px,result.after.rms_px])
		return
	var p := CalibrationProfile.make(result.optics,last_fit_input.capture_config,result,active.get("profile_id",""),
		_observer(),_spatial(),motion)
	if CalibrationProfile.write_slot("candidate",p) != OK:
		_message("Не удалось сохранить кандидат")
		return
	candidate=p
	if baseline.is_empty() and result.get("baseline") is Dictionary:
		var initial := CalibrationProfile.make(result.baseline,last_fit_input.capture_config,{}, "", {}, {}, {})
		initial.status="baseline"
		initial.provenance.optics.source=result.prior_source
		if CalibrationProfile.write_slot("baseline",initial)==OK:
			baseline=initial
	_message("Кандидат B · контроль RMS %.2f → %.2f px. Откройте «Профили»" % [result.before.rms_px,result.after.rms_px])

func _observer() -> Dictionary:
	var pose: Dictionary = latest.get("pose",{})
	var measured: Variant = height_box.value if height_box.value>0 else null
	return {"tape_height_m":measured,"optical_height_m":pose.get("height_m"),
		"source":"tape_and_current_pose","valid":pose.get("valid",false)}

func _preview(option: int) -> void:
	if option == 2 and not CalibrationProfile.compatible(candidate,capture_config):
		_message("Кандидат несовместим с открытой камерой")
		return
	if option == 1 and not CalibrationProfile.compatible(baseline,capture_config) and (not solved.has("baseline") or last_fit_input.get("capture_config") != capture_config):
		_message("Исходный профиль пока отсутствует")
		return
	apply_choice=option
	_configure()
	_message(["Активный профиль","Просмотр A","Просмотр B"][option])

func _accept() -> void:
	if not CalibrationProfile.compatible(candidate,capture_config):
		_message("Откройте ту же камеру и выберите совместимый кандидат")
		return
	var accepted := candidate.duplicate(true)
	accepted.status="accepted"
	if not active.is_empty() and CalibrationProfile.write_slot("baseline",active)!=OK:
		_message("Не удалось сохранить исходный профиль")
		return
	if CalibrationProfile.write_slot("active",accepted)!=OK:
		_message("Запись активного профиля не удалась")
		return
	if not active.is_empty():
		baseline=active
	active=accepted
	_preview(0)

func _reject() -> void:
	candidate={}
	var folder := ProjectSettings.globalize_path(CalibrationProfile.STORE)
	for file in ["candidate.json","candidate.json.bak"]:
		if FileAccess.file_exists(folder.path_join(file)):
			DirAccess.remove_absolute(folder.path_join(file))
	_preview(0)

func _rollback() -> void:
	if not CalibrationProfile.compatible(baseline,capture_config):
		_message("Нет совместимого исходного профиля")
		return
	var previous := active
	var chosen := baseline.duplicate(true)
	if CalibrationProfile.write_slot("active",chosen)!=OK:
		_message("Ошибка отката")
		return
	active=chosen
	if not previous.is_empty() and CalibrationProfile.write_slot("baseline",previous)==OK:
		baseline=previous
	_preview(0)

func _export_profile(human: bool) -> void:
	var p := candidate if apply_choice==2 or active.is_empty() else active
	if p.is_empty():
		_message("Нет профиля для экспорта")
		return
	if human:
		_export("devileyes-profile.txt","text/plain",CalibrationProfile.report(p))
	else:
		_export("devileyes-profile.json","application/json",JSON.stringify(p,"  ",false,true))

func _export_group() -> void:
	var p := candidate if apply_choice==2 or active.is_empty() else active
	var key:=profile_group.get_item_text(profile_group.selected)
	if p.is_empty() or not p.groups.has(key):
		_message("Нет данных выбранной группы")
		return
	_export("devileyes-"+key+".json","application/json",JSON.stringify({
		"format":"devileyes_profile_group","schema_version":1,"group":key,
		"value":p.groups[key],"capture_config":p.capture_config,"parent_profile_id":p.profile_id
	},"  ",false,true))

func _apply_group(packet: Dictionary) -> void:
	var key: Variant=packet.get("group")
	var value: Variant=packet.get("value")
	if packet.get("schema_version")!=1 or key not in ["optics","observer","spatial","adapter_motion"] or not value is Dictionary:
		_message("Неподдерживаемая группа профиля")
		return
	var current := candidate if not candidate.is_empty() else active
	if current.is_empty() or not CalibrationProfile.compatible(packet,current.capture_config):
		_message("Для импорта группы нужен профиль той же камеры")
		return
	if key=="optics" and not CalibrationProfile.optics_valid(value):
		_message("Невалидная оптика в группе")
		return
	var p:=current.duplicate(true)
	p.parent_profile_id=current.profile_id
	p.status="candidate"
	p.groups[key]=value
	p.groups.projection={"rectified_K":CalibrationProfile.rectified(p.groups.optics)}
	if not CalibrationProfile.valid(p) or CalibrationProfile.write_slot("candidate",p)!=OK:
		_message("Не удалось сохранить группу в кандидата")
		return
	candidate=p
	_message("Группа импортирована в кандидат")

func _import_legacy(text: String) -> void:
	var current := candidate if not candidate.is_empty() else active
	if current.is_empty():
		_message("Для сохранения legacy нужна основа профиля")
		return
	var cfg := ConfigFile.new()
	if cfg.parse(text)!=OK or cfg.get_sections().is_empty():
		_message("Некорректный legacy CFG")
		return
	var p := current.duplicate(true)
	p.status="candidate"
	p.groups["legacy_reference"]={"format":"explicit_cfg_text","source":"legacy","value":text}
	if CalibrationProfile.write_slot("candidate",p)==OK:
		candidate=p
		_message("Legacy CFG сохранён как справочный снимок кандидата")
	else:
		_message("Не удалось сохранить legacy CFG")

func _export(name: String,mime: String,content: String) -> void:
	if plugin != null:
		if not plugin.export_document(name,mime,content):
			_message("Дождитесь сохранения или уменьшите объём записи")
		return
	var picker := FileDialog.new()
	picker.access=FileDialog.ACCESS_FILESYSTEM
	picker.file_mode=FileDialog.FILE_MODE_SAVE_FILE
	picker.current_file=name
	add_child(picker)
	picker.canceled.connect(picker.queue_free)
	picker.file_selected.connect(func(path: String) -> void:
		var file := FileAccess.open(path,FileAccess.WRITE)
		if file != null:
			file.store_string(content)
			file.close()
			_message("Файл сохранён")
		else:
			_message("Не удалось сохранить файл")
		picker.queue_free())
	picker.popup_centered_ratio(.8)

func _import(kind: String) -> void:
	file_kind=kind
	if plugin != null:
		if not plugin.import_document():
			_message("Дождитесь завершения предыдущей операции")
		return
	var picker := FileDialog.new()
	picker.access=FileDialog.ACCESS_FILESYSTEM
	picker.file_mode=FileDialog.FILE_MODE_OPEN_FILE
	add_child(picker)
	picker.canceled.connect(picker.queue_free)
	picker.file_selected.connect(func(path: String) -> void:
		var file := FileAccess.open(path,FileAccess.READ)
		if file != null and file.get_length() <= ExperimentLog.MAX_BYTES:
			_import_text(file.get_as_text())
		else:
			_message("Файл недоступен или превышает ограничение объёма")
		picker.queue_free())
	picker.popup_centered_ratio(.8)

func _import_text(content: String) -> void:
	if file_kind=="legacy":
		_import_legacy(content)
		return
	if file_kind=="profile":
		var p: Variant = JSON.parse_string(content)
		if p is Dictionary and p.get("format")=="devileyes_profile_group":
			_apply_group(p)
			return
		if not CalibrationProfile.valid(p):
			_message("Неподдерживаемый или повреждённый профиль")
			return
		if not capture_config.is_empty() and not CalibrationProfile.compatible(p,capture_config):
			_message("Профиль другого устройства или конфигурации камеры")
			return
		p.status="candidate"
		p.groups.projection={"rectified_K":CalibrationProfile.rectified(p.groups.optics)}
		# Room-local pose and map are not applied by importing the file.
		if CalibrationProfile.write_slot("candidate",p)==OK:
			candidate=p
			_message("Импортирован кандидат B")
		else:
			_message("Ошибка сохранения кандидата")
		return
	var records := ExperimentLog.decode(content)
	for i in range(records.size()-1,-1,-1):
		if records[i].kind=="fit_input" and records[i].get("input") is Dictionary:
			last_fit_input=records[i].input
			_run_fit()
			return
	_message("В JSONL нет валидного входа для повторного расчёта")

func _record() -> void:
	if logbook.recording:
		_message("Сначала остановите текущую запись")
		return
	var room := DirAccess.open("user://")
	if room != null and room.get_space_left() < 12*1024*1024:
		_message("Недостаточно свободного места для записи")
		return
	motion_series="train"
	logbook.begin({"id":str(Time.get_unix_time_from_system()),"type":active_experiment,
		"notes":notes_box.text,"capture_config":capture_config,"profile_id":active.get("profile_id"),
		"geometry":_spatial(),"observer":_observer(),"optics":_current_optics()})
	if not last_fit_input.is_empty():
		logbook.add({"kind":"fit_input","input":last_fit_input})
	_message("Запись измерений начата")

func _end_record() -> void:
	logbook.add({"kind":"note","text":notes_box.text})
	logbook.recording=false
	if cv_times.is_empty():
		_message("Запись остановлена · %d строк" % logbook.rows.size())
	else:
		var times:=cv_times.duplicate()
		times.sort()
		_message("Запись остановлена · %d строк · CV p50 / p95 %.1f / %.1f мс" % [
			logbook.rows.size(),times[times.size()/2],times[ceili(times.size()*.95)-1]])

func _evaluate_motion() -> void:
	if motion_worker != null:
		_message("Динамика уже рассчитывается")
		return
	var samples_train := MotionEvaluator.samples(logbook.rows,"train")
	var samples_control := MotionEvaluator.samples(logbook.rows,"control")
	var geometry: Dictionary = logbook.rows[0].experiment.geometry if not logbook.rows.is_empty() else {}
	var optics: Variant = logbook.rows[0].experiment.get("optics") if not logbook.rows.is_empty() else null
	var used_optics: Dictionary = optics if optics is Dictionary else {}
	motion_worker=Thread.new()
	var result:=motion_worker.start(MotionEvaluator.evaluate.bind(samples_train,samples_control,geometry,used_optics),Thread.PRIORITY_LOW)
	if result!=OK:
		motion_worker=null
		_message("Не удалось запустить расчёт динамики")
	else:
		_message("Сравнение учебной и контрольной серий поворотов")

func _motion_completed() -> void:
	motion=motion_worker.wait_to_finish()
	motion_worker=null
	if not candidate.is_empty():
		candidate.groups.adapter_motion=motion
		CalibrationProfile.write_slot("candidate",candidate)
	if motion.has("before"):
		_message("%s · RMS %.2f → %.2f°" % [motion.reason,motion.before.rms_deg,motion.after.rms_deg])
	else:
		_message(motion.reason)

func _show_state() -> void:
	optics_label.text="Обучение %d/15 · отдельный контроль %d/5" % [train.size(),validation.size()]

func _process(_delta: float) -> void:
	if motion_worker != null and not motion_worker.is_alive():
		_motion_completed()
	if plugin == null:
		return
	var read_document: String = plugin.take_document()
	if not read_document.is_empty():
		var transfer: Variant = JSON.parse_string(read_document)
		if transfer is Dictionary:
			if transfer.has("contents"):
				_import_text(transfer.contents)
			else:
				_message(transfer.get("error","Файл сохранён через Android"))
	var result: String = plugin.take_result()
	if not result.is_empty():
		var value: Variant = JSON.parse_string(result)
		if value is Dictionary:
			_finish_fit(value)
	if not started:
		return
	var raw: String=plugin.take_frame()
	if raw.is_empty():
		if startup_notice.is_empty() or startup_notice.begins_with("Камера"):
			status_label.text=plugin.camera_status()
		return
	var data: Variant=JSON.parse_string(raw)
	if not data is Dictionary:
		return
	var config: Variant=JSON.parse_string(plugin.camera_config())
	if config is Dictionary and not config.is_empty() and config != capture_config:
		capture_config=config
		_configure()
	var image := Image.new()
	if image.load_jpg_from_buffer(Marshalls.base64_to_raw(data.image)) != OK:
		return
	data.erase("image")
	latest=data
	last_render_us=Time.get_ticks_usec()
	if preview_texture != null and preview_texture.get_size() == Vector2(image.get_size()):
		preview_texture.update(image)
	else:
		preview_texture=ImageTexture.create_from_image(image)
	finder.real=preview_texture
	finder.source_size=Vector2(data.width,data.height)
	finder.markers=data.markers
	finder.pose=data.pose
	_draw_pose(data)
	finder.queue_redraw()
	_measure(data)

func _draw_pose(frame: Dictionary) -> void:
	var pose: Dictionary = frame.pose
	var adapter: Variant=frame.get("orientation")
	if source.selected==0 and pose.get("valid",false):
		binding.apply_optical(pose)
		anchor_set=false
	elif source.selected==1 and adapter is Dictionary:
		var v: Array=adapter.quaternion_xyzw
		var q:=Quaternion(v[0],v[1],v[2],v[3]).normalized()
		var correction: Variant=active.get("groups",{}).get("adapter_motion",{}).get("axis_correction_xyzw")
		if correction is Array and correction.size()==4 and correction.all(CalibrationProfile.valid_number):
			var adjustment:=Quaternion(correction[0],correction[1],correction[2],correction[3])
			if adjustment.length_squared()>0.5:
				q=(q*adjustment.normalized()).normalized()
		if not anchor_set:
			var current := camera.global_basis.orthonormalized()
			optical_anchor=(binding.scene_anchor.basis.inverse()*current).get_rotation_quaternion()
			adapter_anchor=q
			anchor_set=true
		var changed: Quaternion=(optical_anchor*adapter_anchor.inverse()*q).normalized()
		var anchor_transform := binding.scene_anchor.affine_inverse() * camera.global_transform
		binding.apply_transform(Transform3D(Basis(changed),anchor_transform.origin/binding.scene_units_per_m))

func _measure(frame: Dictionary) -> void:
	var ids := PackedStringArray()
	for item: Dictionary in frame.markers:
		ids.append(str(int(item.id)))
	var pose: Dictionary=frame.pose
	cv_times.append(float(frame.cv_ms))
	if cv_times.size()>120:
		cv_times.pop_front()
	var label := "Поза недоступна · камера заморожена"
	if pose.get("valid",false):
		label="Пол %.3f м · RMS %.2f px" % [pose.height_m,pose.quality.rms_px]
		if height_box.value>0:
			label+=" · Δ высоты %+.3f м" % (float(pose.height_m)-height_box.value)
	if source.selected==1:
		label="Адаптер · позиция заморожена"
	metrics_label.text="ID %s · CV %.1f мс · %.1f кадр/с\n%s" % [" ".join(ids) if not ids.is_empty() else "—",frame.cv_ms,frame.fps,label]
	var k: Variant=_current_optics()
	if k is Dictionary:
		var angles:=CalibrationProfile.fov(CalibrationProfile.rectified(k))
		metrics_label.text+=" · FOV %.0f°×%.0f°" % [rad_to_deg(angles.x),rad_to_deg(angles.y)]
	if startup_notice.is_empty():
		status_label.text=pose.get("reason",plugin.camera_status())
	if last_render_us > 0 and logbook.recording:
		var record := frame.duplicate(true)
		var t:=camera.global_transform
		record.kind="frame"
		record.motion_series=motion_series
		record.godot_render_tick_us=str(last_render_us)
		record.applied_center_scene=[t.origin.x,t.origin.y,t.origin.z]
		var q:=t.basis.get_rotation_quaternion()
		record.applied_orientation_xyzw=[q.x,q.y,q.z,q.w]
		record.profile_view=apply_choice
		logbook.add(record)
		if logbook.truncated:
			_message("Запись остановлена по лимиту. Экспортируйте серию")

func _notification(what: int) -> void:
	if what==NOTIFICATION_APPLICATION_PAUSED and finder != null:
		finder.real=null
		finder.markers=[]
		finder.pose={}
		finder.queue_redraw()
		latest={}
		last_render_us=0

func _exit_tree() -> void:
	if motion_worker != null:
		motion_worker.wait_to_finish()
		motion_worker=null
