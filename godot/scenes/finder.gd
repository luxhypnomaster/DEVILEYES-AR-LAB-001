extends Control

var real: Texture2D
var virtual: Texture2D
var markers: Array = []
var pose := {}
var opacity := 0.55
var mode := 3
var source_size := Vector2(480,640)

func _draw() -> void:
	var box := SpatialBinding.fit_rect(size,source_size.x,source_size.y)
	draw_rect(Rect2(Vector2.ZERO,size),Color("#101b25"))
	if real != null and mode != 1:
		draw_texture_rect(real,box,false)
	if virtual != null and mode != 0:
		draw_texture_rect(virtual,box,false,Color(1,1,1,1.0 if mode == 1 else opacity))
	if mode != 3:
		return
	var xy_scale := box.size / source_size
	var id_to_offset := {}
	for j in range(pose.get("used_ids",[]).size()):
		id_to_offset[pose.used_ids[j]] = j*8
	for marker: Dictionary in markers:
		var xy: Array = marker.get("view_corners",marker.corners)
		var poly := PackedVector2Array()
		for j in range(4):
			poly.append(box.position+Vector2(xy[2*j],xy[2*j+1])*xy_scale)
		poly.append(poly[0])
		draw_polyline(poly,Color("#6af8cd"),2.0,true)
		draw_string(ThemeDB.fallback_font,poly[0]-Vector2(0,5),str(int(marker.id)),HORIZONTAL_ALIGNMENT_LEFT,-1,18,Color("#b7ffe9"))
		if id_to_offset.has(marker.id):
			var offset: int = id_to_offset[marker.id]
			var predicted: Array = pose.get("projected_view",[])
			if predicted.size() >= offset+8:
				for j in range(4):
					var point := box.position+Vector2(predicted[offset+2*j],predicted[offset+2*j+1])*xy_scale
					draw_circle(point,2.4,Color("#ffd889"))
					draw_line(poly[j],point,Color("#ffd889"),1.0)
