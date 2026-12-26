package io.github.devileyes.arlab;

import android.Manifest;
import android.app.Activity;
import android.content.Intent;
import android.content.pm.PackageManager;
import android.hardware.Sensor;
import android.hardware.SensorEvent;
import android.hardware.SensorEventListener;
import android.hardware.SensorManager;
import android.net.Uri;
import android.os.SystemClock;
import android.util.Base64;
import java.io.*;
import java.nio.charset.StandardCharsets;
import java.util.ArrayDeque;
import java.util.ArrayList;
import java.util.List;
import java.util.concurrent.*;
import java.util.concurrent.atomic.*;
import org.godotengine.godot.Godot;
import org.godotengine.godot.plugin.GodotPlugin;
import org.godotengine.godot.plugin.UsedByGodot;
import org.json.*;
import org.opencv.android.OpenCVLoader;
import org.opencv.calib3d.Calib3d;
import org.opencv.core.*;
import org.opencv.imgcodecs.Imgcodecs;
import org.opencv.imgproc.Imgproc;
import org.opencv.objdetect.*;

public final class CalibrationPlugin extends GodotPlugin implements CameraProvider.Listener,SensorEventListener {
    private static final int CAMERA=6501, WRITE=6502, READ=6503;
    private static final int MAX_DOCUMENT=8*1024*1024;
    private CameraProvider camera;
    private SensorManager sensors;
    private boolean wanted;
    private boolean captureOpen;
    private boolean resumed;
    private boolean dead;
    private final ExecutorService solveWorker=Executors.newSingleThreadExecutor();
    private final ExecutorService ioWorker=Executors.newSingleThreadExecutor();
    private final AtomicBoolean solving=new AtomicBoolean(), cancellation=new AtomicBoolean(), transferring=new AtomicBoolean();
    private final AtomicReference<String> result=new AtomicReference<>(""), latest=new AtomicReference<>(""), document=new AtomicReference<>("");
    private volatile String status="Камера выключена";
    private volatile JSONObject configuration=new JSONObject();
    private volatile Reference reference=new Reference(null,new JSONObject(),4,.15);
    private final ArrayDeque<TimedOrientation> orientations=new ArrayDeque<>();
    private volatile float[] gravity;
    private String documentToWrite;
    private ArucoDetector detector;
    private CalibrationMath.Optics previousOptics;
    private Mat remapX,remapY;
    private long previousArrival;
    private long processed;
    private double fps;
    private record Reference(CalibrationMath.Optics optics,JSONObject map,int floor,double side) {}
    private record TimedOrientation(long ns,double[] q) {}

    public CalibrationPlugin(Godot godot) {super(godot);}
    @Override public String getPluginName() {return "DevileyesCalibration";}

    @UsedByGodot public void start_camera() {
        Activity a=getActivity();
        if(a==null) return;
        a.runOnUiThread(()->{
            wanted=true;
            if (a.checkSelfPermission(Manifest.permission.CAMERA)!=PackageManager.PERMISSION_GRANTED) {
                status="Нужен доступ к задней камере";
                a.requestPermissions(new String[]{Manifest.permission.CAMERA},CAMERA);
            } else if(resumed) open(a);
        });
    }
    @UsedByGodot public void stop_camera() {
        Activity a=getActivity();
        if(a==null) return;
        a.runOnUiThread(()->{ wanted=false; stopCapture(); });
    }
    private void open(Activity a) {
        if(dead || captureOpen) return;
        try {
            if (!OpenCVLoader.initLocal()) throw new IllegalStateException("Нет OpenCV для текущего ABI");
            sensors=a.getSystemService(SensorManager.class);
            if(sensors!=null) {
                Sensor orient=sensors.getDefaultSensor(Sensor.TYPE_GAME_ROTATION_VECTOR);
                Sensor up=sensors.getDefaultSensor(Sensor.TYPE_GRAVITY);
                if(orient!=null) sensors.registerListener(this,orient,SensorManager.SENSOR_DELAY_GAME);
                if(up!=null) sensors.registerListener(this,up,SensorManager.SENSOR_DELAY_GAME);
            }
            status="Открывается задняя камера";
            if(camera==null) camera=new CameraProvider(a,this);
            captureOpen=true;
            camera.start();
        } catch(Exception | LinkageError e) { status="OpenCV: "+CameraProvider.message(e); }
    }

    private void stopCapture() {
        if(camera!=null) camera.stop();
        captureOpen=false;
        if(sensors!=null) sensors.unregisterListener(this);
        synchronized(orientations) { orientations.clear(); }
        gravity=null;
        latest.set("");
        status="Камера выключена";
    }
    @Override public void onMainPause() { resumed=false;stopCapture(); }
    @Override public void onMainResume() {
        resumed=true;
        Activity a=getActivity();
        if(wanted && a!=null && a.checkSelfPermission(Manifest.permission.CAMERA)==PackageManager.PERMISSION_GRANTED) open(a);
    }
    @Override public void onMainDestroy() {
        dead=true;
        stopCapture();
        if(camera!=null) {camera.destroy();camera=null;}
        cancellation.set(true);
        solveWorker.shutdownNow();
        ioWorker.shutdownNow();
    }
    @Override public void onMainRequestPermissionsResult(int code,String[] permissions,int[] grants) {
        if(code!=CAMERA) return;
        if(grants.length>0 && grants[0]==PackageManager.PERMISSION_GRANTED) {
            Activity a=getActivity();
            if(wanted && resumed && a!=null) open(a);
        } else {
            wanted=false;
            status="Камера недоступна. Разрешение можно выдать в настройках Android";
        }
    }

    @UsedByGodot public String camera_status() {return status;}
    @UsedByGodot public String take_frame() {return latest.getAndSet("");}
    @UsedByGodot public String take_result() {return result.getAndSet("");}
    @UsedByGodot public String take_document() {return document.getAndSet("");}
    @UsedByGodot public String camera_config() {return configuration.toString();}

    @UsedByGodot public String configure(String input) {
        try {
            JSONObject data=new JSONObject(input);
            CalibrationMath.Optics optics=data.isNull("optics")?null:CalibrationMath.Optics.parse(data.getJSONObject("optics"));
            JSONObject map=data.optJSONObject("map");
            if(map==null) map=new JSONObject();
            int floor=data.getInt("floor_id");
            double side=data.getDouble("floor_side_m");
            if(floor<0 || floor>8) throw new IllegalArgumentException("ID пола должен быть от 0 до 8");
            CalibrationMath.square(side,true);
            for(var keys=map.keys();keys.hasNext();) {
                String key=keys.next();
                int id=Integer.parseInt(key);
                if(id<0 || id>8 || id==floor) throw new IllegalArgumentException("Карта содержит недопустимый ID");
                validateSquare(CalibrationMath.doubles(map.getJSONArray(key),12));
            }
            reference=new Reference(optics,map,floor,side);
            return "";
        } catch(Exception e) {return CameraProvider.message(e);}
    }

    private static void validateSquare(double[] v) {
        double[][] edges=new double[4][3];
        double[] lens=new double[4];
        for(int i=0;i<4;i++) for(int j=0;j<3;j++) {
            double length=v[3*((i+1)%4)+j]-v[3*i+j];
            edges[i][j]=length;
            lens[i]+=length*length;
        }
        double nominal=Math.sqrt(lens[0]);
        if (nominal<.025||nominal>.8) throw new IllegalArgumentException("Некорректная сторона в карте");
        for(int i=0;i<4;i++) {
            double cosNumerator=0, closure=0;
            for(int j=0;j<3;j++) {
                cosNumerator+=edges[i][j]*edges[(i+1)%4][j];
                closure+=Math.pow(edges[i][j]+edges[(i+2)%4][j],2);
            }
            if(Math.abs(Math.sqrt(lens[i])/nominal-1)>.05 || Math.abs(cosNumerator)>lens[0]*.05 || closure>lens[0]*.0064)
                throw new IllegalArgumentException("Углы карты не образуют квадрат в порядке TL/TR/BR/BL");
        }
    }

    @UsedByGodot public boolean optimize(String input) {
        if(input.length()>MAX_DOCUMENT || !solving.compareAndSet(false,true)) return false;
        cancellation.set(false);
        result.set("");
        try {
            solveWorker.submit(()->{
                try {
                    if(!OpenCVLoader.initLocal()) throw new IllegalStateException("OpenCV не загрузился");
                    JSONObject solved=CalibrationMath.optimize(new JSONObject(input),cancellation::get);
                    if(cancellation.get()) throw new CancellationException();
                    result.set(solved.toString());
                } catch(CancellationException e) {
                    result.set(error("Расчёт отменён"));
                } catch(Exception | LinkageError e) {
                    result.set(error(CameraProvider.message(e)));
                } finally { solving.set(false); }
            });
            return true;
        } catch(RejectedExecutionException e) {solving.set(false);return false;}
    }
    @UsedByGodot public void cancel_optimization() {cancellation.set(true);}

    private static String error(String message) {
        try {return new JSONObject().put("error",message).toString();}
        catch(JSONException e) {return "{\"error\":\"internal\"}";}
    }

    @Override public void opened(JSONObject config) {
        configuration=config;
        Reference old=reference;
        reference=new Reference(null,old.map,old.floor,old.side);
        status="Камера работает";
        previousArrival=0;
        processed=0;
        fps=0;
    }
    @Override public void status(String message) {status=message;}
    @Override public void closed() {
        if(remapX!=null) {remapX.release();remapY.release();remapX=null;remapY=null;}
        previousOptics=null;
        detector=null;
        latest.set("");
    }
    @Override public synchronized void image(Mat i420,int rotation,long sensor,long arrival,long captured) {
        try (CalibrationMath.Mats memory=new CalibrationMath.Mats()) {
            Mat color=memory.keep(new Mat());
            Imgproc.cvtColor(i420,color,Imgproc.COLOR_YUV2BGR_I420);
            Mat upright=memory.keep(new Mat());
            switch(rotation) {
                case 90 -> Core.rotate(color,upright,Core.ROTATE_90_CLOCKWISE);
                case 180 -> Core.rotate(color,upright,Core.ROTATE_180);
                case 270 -> Core.rotate(color,upright,Core.ROTATE_90_COUNTERCLOCKWISE);
                default -> color.copyTo(upright);
            }
            Mat gray=memory.keep(new Mat());
            Imgproc.cvtColor(upright,gray,Imgproc.COLOR_BGR2GRAY);
            JSONArray markers=detect(gray,memory);
            Reference current=reference;
            CalibrationMath.Optics k=current.optics;
            if (k!=null && (k.w()!=gray.cols()||k.h()!=gray.rows())) k=null;
            Mat preview=upright;
            JSONObject pose=new JSONObject().put("valid",false).put("reason","Сначала откалибруйте оптику");
            boolean realtime="REALTIME".equals(configuration.optString("timestamp_source")) && sensor>0 && arrival>=sensor && arrival-sensor<2_000_000_000L;
            float[] g=gravity;
            if(k!=null) {
                prepareRemap(k);
                preview=memory.keep(new Mat());
                Imgproc.remap(upright,preview,remapX,remapY,Imgproc.INTER_LINEAR);
                if(markers.length()>0) {
                    pose=CalibrationMath.pose(markers,current.map,k,current.floor,current.side,g==null?null:new JSONArray(g));
                    for(int i=0;i<markers.length();i++) {
                        JSONObject marker=markers.getJSONObject(i);
                        marker.put("view_corners",rectify(marker.getJSONArray("corners"),k,memory));
                    }
                    if(pose.optBoolean("valid")) {
                        JSONArray predicted=pose.getJSONArray("projected_raw"), rectified=new JSONArray();
                        for(int i=0;i<predicted.length();i+=8) {
                            JSONArray group=new JSONArray();
                            for(int j=0;j<8;j++) group.put(predicted.getDouble(i+j));
                            JSONArray xy=rectify(group,k,memory);
                            for(int j=0;j<xy.length();j++) rectified.put(xy.getDouble(j));
                        }
                        pose.put("projected_view",rectified);
                    }
                } else pose.put("reason","Опорный репер не виден");
            }
            MatOfByte jpeg=memory.keep(new MatOfByte());
            MatOfInt encoding=memory.keep(new MatOfInt(Imgcodecs.IMWRITE_JPEG_QUALITY,75));
            if(!Imgcodecs.imencode(".jpg",preview,jpeg,encoding)) throw new IllegalStateException("Не удалось закодировать кадр");
            if(previousArrival>0) {
                double rate=1e9/Math.max(1,arrival-previousArrival);
                fps=fps==0?rate:.9*fps+.1*rate;
            }
            previousArrival=arrival;
            long ended=SystemClock.elapsedRealtimeNanos();
            JSONObject data=new JSONObject().put("image",Base64.encodeToString(jpeg.toArray(),Base64.NO_WRAP))
                .put("width",preview.cols()).put("height",preview.rows()).put("markers",markers).put("pose",pose)
                .put("sensor_ns",Long.toString(sensor)).put("arrival_ns",Long.toString(arrival))
                .put("processed_ns",Long.toString(ended)).put("cv_ms",(ended-arrival)*1e-6)
                .put("capture_arrival_ms",realtime?(arrival-sensor)*1e-6:JSONObject.NULL)
                .put("fps",fps).put("processed_frames",++processed).put("capture_callbacks",captured)
                .put("clock_valid",realtime).put("rectified",k!=null)
                .put("orientation",realtime?interpolate(sensor):JSONObject.NULL);
            if(g!=null) data.put("gravity_device",new JSONArray(g));
            latest.set(data.toString());
        } catch(Exception | LinkageError e) {
            status="Обработка: "+CameraProvider.message(e);
        }
    }

    private JSONArray detect(Mat gray, CalibrationMath.Mats memory) throws JSONException {
        if(detector==null) {
            DetectorParameters parameters=new DetectorParameters();
            parameters.set_cornerRefinementMethod(Objdetect.CORNER_REFINE_SUBPIX);
            detector=new ArucoDetector(Objdetect.getPredefinedDictionary(Objdetect.DICT_4X4_50),parameters);
        }
        List<Mat> corners=new ArrayList<>();
        Mat ids=memory.keep(new Mat());
        JSONArray json=new JSONArray();
        try {
            detector.detectMarkers(gray,corners,ids);
            for(int i=0;i<ids.rows();i++) {
                int id=(int)ids.get(i,0)[0];
                if(id<0 || id>8) continue;
                float[] flat=new float[8];
                corners.get(i).get(0,0,flat);
                JSONArray xy=new JSONArray();
                double smallest=Double.POSITIVE_INFINITY;
                for(int p=0;p<4;p++) {
                    int q=(p+1)%4;
                    smallest=Math.min(smallest,Math.hypot(flat[2*p]-flat[2*q],flat[2*p+1]-flat[2*q+1]));
                    xy.put(flat[p*2]).put(flat[p*2+1]);
                }
                if(smallest>=16) json.put(new JSONObject().put("id",id).put("corners",xy).put("min_edge_px",smallest));
            }
        } finally { corners.forEach(Mat::release); }
        return json;
    }
    private void prepareRemap(CalibrationMath.Optics k) {
        if(k==previousOptics && remapX!=null) return;
        if(remapX!=null) {remapX.release();remapY.release();}
        remapX=new Mat();remapY=new Mat();
        try (CalibrationMath.Mats m=new CalibrationMath.Mats()) {
            Calib3d.initUndistortRectifyMap(k.matrix(m),m.keep(new MatOfDouble(k.d())),m.keep(Mat.eye(3,3,CvType.CV_64F)),
                k.rectified().matrix(m),new Size(k.w(),k.h()),CvType.CV_16SC2,remapX,remapY);
        }
        previousOptics=k;
    }
    private JSONArray rectify(JSONArray raw,CalibrationMath.Optics k,CalibrationMath.Mats m) throws JSONException {
        MatOfPoint2f a=m.keep(new MatOfPoint2f(CalibrationMath.pixels(raw))),b=m.keep(new MatOfPoint2f());
        Calib3d.undistortPoints(a,b,k.matrix(m),m.keep(new MatOfDouble(k.d())),m.keep(Mat.eye(3,3,CvType.CV_64F)),k.rectified().matrix(m));
        JSONArray result=new JSONArray();
        for(Point p:b.toArray()) result.put(p.x).put(p.y);
        return result;
    }

    @Override public void onSensorChanged(SensorEvent event) {
        if(event.sensor.getType()==Sensor.TYPE_GRAVITY) {gravity=event.values.clone();return;}
        float[] q=new float[4];
        SensorManager.getQuaternionFromVector(q,event.values);
        synchronized(orientations) {
            if(orientations.size()==160) orientations.removeFirst();
            orientations.addLast(new TimedOrientation(event.timestamp,new double[]{q[1],q[2],q[3],q[0]}));
        }
    }
    @Override public void onAccuracyChanged(Sensor sensor,int accuracy) {}
    private Object interpolate(long ns) throws JSONException {
        synchronized(orientations) {
            TimedOrientation prev=null;
            for(TimedOrientation next:orientations) {
                if(next.ns>=ns && prev!=null && next.ns-prev.ns<=90_000_000L && next.ns>prev.ns) {
                    return new JSONObject().put("source","android_game_rotation_vector").put("sample_before_ns",Long.toString(prev.ns))
                        .put("sample_after_ns",Long.toString(next.ns)).put("quaternion_xyzw",new JSONArray(slerp(prev.q,next.q,(ns-prev.ns)/(double)(next.ns-prev.ns))));
                }
                if(next.ns>ns) break;
                prev=next;
            }
        }
        return JSONObject.NULL;
    }
    static double[] slerp(double[] from,double[] to,double t) {
        double dot=0;
        for(int i=0;i<4;i++) dot+=from[i]*to[i];
        double sign=dot<0?-1:1;
        double theta=Math.acos(Math.min(1,Math.abs(dot)));
        double a=1-t,b=t;
        if(theta>.001) {a=Math.sin((1-t)*theta)/Math.sin(theta); b=Math.sin(t*theta)/Math.sin(theta);}
        double[] out=new double[4];
        double norm=0;
        for(int i=0;i<4;i++) {out[i]=a*from[i]+sign*b*to[i];norm+=out[i]*out[i];}
        for(int i=0;i<4;i++) out[i]/=Math.sqrt(norm);
        return out;
    }

    @UsedByGodot public boolean export_document(String name,String mime,String contents) {
        Activity a=getActivity();
        if(a==null || contents.length()>MAX_DOCUMENT || !transferring.compareAndSet(false,true)) return false;
        a.runOnUiThread(()->{
            documentToWrite=contents;
            try {
                Intent intent=new Intent(Intent.ACTION_CREATE_DOCUMENT).addCategory(Intent.CATEGORY_OPENABLE)
                    .setType(mime).putExtra(Intent.EXTRA_TITLE,name);
                a.startActivityForResult(intent,WRITE);
            } catch(Exception e) { documentToWrite=null;document.set(error(CameraProvider.message(e)));transferring.set(false); }
        });
        return true;
    }
    @UsedByGodot public boolean import_document() {
        Activity a=getActivity();
        if(a==null || !transferring.compareAndSet(false,true)) return false;
        a.runOnUiThread(()->{
            try {
                a.startActivityForResult(new Intent(Intent.ACTION_OPEN_DOCUMENT).addCategory(Intent.CATEGORY_OPENABLE).setType("*/*"),READ);
            } catch(Exception e) { document.set(error(CameraProvider.message(e)));transferring.set(false); }
        });
        return true;
    }
    @Override public void onMainActivityResult(int request,int code,Intent data) {
        if(request!=WRITE && request!=READ) return;
        String outgoing=documentToWrite;
        documentToWrite=null;
        if(code!=Activity.RESULT_OK || data==null || data.getData()==null || getActivity()==null) {
            transferring.set(false);return;
        }
        final Uri uri=data.getData();
        final var resolver=getActivity().getContentResolver();
        ioWorker.submit(()->{
            try {
                if(request==WRITE) {
                    byte[] content=outgoing.getBytes(StandardCharsets.UTF_8);
                    if(content.length>MAX_DOCUMENT) throw new IOException("Документ превышает 8 МиБ");
                    try(OutputStream stream=resolver.openOutputStream(uri,"wt")) {
                        if(stream==null) throw new IOException("Нет доступа к файлу");
                        stream.write(content);
                    }
                    document.set(new JSONObject().put("saved",true).toString());
                } else {
                    try(InputStream stream=resolver.openInputStream(uri);ByteArrayOutputStream dataOut=new ByteArrayOutputStream()) {
                        if(stream==null) throw new IOException("Нет доступа к файлу");
                        byte[] buffer=new byte[16384];
                        int n;
                        while((n=stream.read(buffer))!=-1) {
                            if(dataOut.size()+n>MAX_DOCUMENT) throw new IOException("Документ превышает 8 МиБ");
                            dataOut.write(buffer,0,n);
                        }
                        document.set(new JSONObject().put("contents",new String(dataOut.toByteArray(),StandardCharsets.UTF_8)).toString());
                    }
                }
            } catch(Exception e) {document.set(error(CameraProvider.message(e)));}
            finally {transferring.set(false);}
        });
    }
}
