package io.github.devileyes.arlab;

import android.annotation.SuppressLint;
import android.content.Context;
import android.graphics.ImageFormat;
import android.graphics.Rect;
import android.hardware.camera2.*;
import android.media.Image;
import android.media.ImageReader;
import android.os.*;
import android.util.Size;
import java.nio.ByteBuffer;
import java.util.Arrays;
import java.util.Collections;
import java.util.Comparator;
import java.util.concurrent.atomic.AtomicLong;
import org.json.*;
import org.opencv.core.*;

final class CameraProvider {
    interface Listener {
        void opened(JSONObject config);
        void image(Mat i420, int rotation, long sensor, long arrival, long captureCount);
        void status(String message);
        void closed();
    }
    private final CameraManager manager;
    private final Listener listener;
    private final HandlerThread thread = new HandlerThread("ar-lab-camera");
    private final Handler handler;
    private final AtomicLong generation = new AtomicLong();
    private CameraDevice camera;
    private CameraCaptureSession session;
    private ImageReader reader;
    private long captures;
    private byte[] packed;
    private long lastFrame;
    private boolean destroyed;

    CameraProvider(Context context, Listener listener) {
        this.manager=context.getSystemService(CameraManager.class);
        this.listener=listener;
        thread.start();
        handler=new Handler(thread.getLooper());
    }

    void start() {
        long ticket=generation.incrementAndGet();
        handler.post(()->{ close(); open(ticket); });
    }
    void stop() {
        generation.incrementAndGet();
        handler.post(()->{close();listener.closed();});
    }
    void destroy() {
        generation.incrementAndGet();
        handler.post(()->{ destroyed=true; close(); listener.closed(); thread.quitSafely(); });
    }

    @SuppressLint("MissingPermission")
    private void open(long ticket) {
        if (destroyed || ticket!=generation.get()) return;
        try {
            String id=null;
            CameraCharacteristics properties=null;
            for (String candidate:manager.getCameraIdList()) {
                CameraCharacteristics c=manager.getCameraCharacteristics(candidate);
                if (!Integer.valueOf(CameraCharacteristics.LENS_FACING_BACK).equals(c.get(CameraCharacteristics.LENS_FACING))) continue;
                if (properties==null || (logical(properties)&&!logical(c))) { id=candidate;properties=c; }
            }
            if (id==null || properties==null) throw new IllegalStateException("Нет задней камеры");
            final String selected=id;
            final CameraCharacteristics p=properties;
            var stream=p.get(CameraCharacteristics.SCALER_STREAM_CONFIGURATION_MAP);
            if (stream==null) throw new IllegalStateException("Нет конфигурации видеопотока");
            Size[] choices=stream.getOutputSizes(ImageFormat.YUV_420_888);
            if (choices==null) throw new IllegalStateException("Камера не поддерживает YUV");
            Size size=Arrays.stream(choices)
                .filter(s->s.getWidth()<=1280 && s.getHeight()<=960 && s.getWidth()%2==0 && s.getHeight()%2==0)
                .min(Comparator.comparingLong(s->Math.abs(s.getWidth()-640L)+Math.abs(s.getHeight()-480L)))
                .orElseThrow(()->new IllegalStateException("Нет подходящего размера YUV"));
            int rotation=number(p.get(CameraCharacteristics.SENSOR_ORIENTATION),0);
            if (rotation%90!=0) throw new IllegalStateException("Неизвестный поворот сенсора");
            int w=size.getWidth(),h=size.getHeight();
            int rotatedW=rotation%180==0?w:h,rotatedH=rotation%180==0?h:w;
            lastFrame=0;
            captures=0;
            packed=new byte[w*h*3/2];
            JSONObject config = new JSONObject()
                .put("camera_id", selected).put("width",rotatedW).put("height",rotatedH)
                .put("sensor_width",w).put("sensor_height",h).put("rotation_cw_deg",rotation)
                .put("camera_logical",logical(p)).put("camera_physical_ids",new JSONArray(Build.VERSION.SDK_INT>=28?p.getPhysicalCameraIds():Collections.emptySet()))
                .put("zoom",1).put("mirror",false).put("device_model",Build.MANUFACTURER+" "+Build.MODEL)
                .put("timestamp_source",number(p.get(CameraCharacteristics.SENSOR_INFO_TIMESTAMP_SOURCE),0)==1?"REALTIME":"UNKNOWN")
                .put("intrinsics_sensor",nullable(p.get(CameraCharacteristics.LENS_INTRINSIC_CALIBRATION)))
                .put("android_api",Build.VERSION.SDK_INT);
            ImageReader current=ImageReader.newInstance(w,h,ImageFormat.YUV_420_888,3);
            reader=current;
            current.setOnImageAvailableListener(r->receive(r,ticket,rotation),handler);
            manager.openCamera(selected,new CameraDevice.StateCallback() {
                @Override public void onOpened(CameraDevice device) {
                    if (ticket!=generation.get()) { device.close();return; }
                    camera=device;
                    configure(device,current,p,config,ticket);
                }
                @Override public void onDisconnected(CameraDevice device) { fail(device,ticket,"Камера отключена"); }
                @Override public void onError(CameraDevice device,int code) { fail(device,ticket,"Ошибка камеры "+code); }
            },handler);
        } catch (Exception e) {
            close();
            listener.status("Камера: "+message(e));
        }
    }

    private static Object nullable(float[] values) {
        JSONArray array=new JSONArray();
        if (values==null) return JSONObject.NULL;
        for(float value:values) array.put(Float.isFinite(value)?value:JSONObject.NULL);
        return array;
    }
    private static boolean logical(CameraCharacteristics p) {
        if (Build.VERSION.SDK_INT<28) return false;
        int[] caps=p.get(CameraCharacteristics.REQUEST_AVAILABLE_CAPABILITIES);
        return caps!=null && Arrays.stream(caps).anyMatch(i->i==CameraCharacteristics.REQUEST_AVAILABLE_CAPABILITIES_LOGICAL_MULTI_CAMERA);
    }

    private void configure(CameraDevice device,ImageReader input,CameraCharacteristics c,JSONObject config,long ticket) {
        try {
            CaptureRequest.Builder request=device.createCaptureRequest(CameraDevice.TEMPLATE_PREVIEW);
            request.addTarget(input.getSurface());
            Rect crop=c.get(CameraCharacteristics.SENSOR_INFO_ACTIVE_ARRAY_SIZE);
            if (crop!=null) {
                request.set(CaptureRequest.SCALER_CROP_REGION,crop);
                config.put("active_crop",new JSONArray(new int[]{crop.left,crop.top,crop.right,crop.bottom}));
            }
            if (Build.VERSION.SDK_INT>=30 && c.get(CameraCharacteristics.CONTROL_ZOOM_RATIO_RANGE)!=null)
                request.set(CaptureRequest.CONTROL_ZOOM_RATIO,1f);
            int focus=contains(c.get(CameraCharacteristics.CONTROL_AF_AVAILABLE_MODES),CaptureRequest.CONTROL_AF_MODE_CONTINUOUS_PICTURE) ?
                CaptureRequest.CONTROL_AF_MODE_CONTINUOUS_PICTURE : CaptureRequest.CONTROL_AF_MODE_OFF;
            request.set(CaptureRequest.CONTROL_AF_MODE,focus);
            request.set(CaptureRequest.CONTROL_VIDEO_STABILIZATION_MODE,CaptureRequest.CONTROL_VIDEO_STABILIZATION_MODE_OFF);
            if (contains(c.get(CameraCharacteristics.LENS_INFO_AVAILABLE_OPTICAL_STABILIZATION),CaptureRequest.LENS_OPTICAL_STABILIZATION_MODE_OFF))
                request.set(CaptureRequest.LENS_OPTICAL_STABILIZATION_MODE,CaptureRequest.LENS_OPTICAL_STABILIZATION_MODE_OFF);
            if (Build.VERSION.SDK_INT>=28 && contains(c.get(CameraCharacteristics.DISTORTION_CORRECTION_AVAILABLE_MODES),CaptureRequest.DISTORTION_CORRECTION_MODE_OFF)) {
                request.set(CaptureRequest.DISTORTION_CORRECTION_MODE,CaptureRequest.DISTORTION_CORRECTION_MODE_OFF);
                config.put("vendor_distortion","requested_off");
            } else config.put("vendor_distortion","device_default");
            config.put("focus_mode",focus).put("stabilization","requested_off");
            device.createCaptureSession(Collections.singletonList(input.getSurface()),new CameraCaptureSession.StateCallback() {
                @Override public void onConfigured(CameraCaptureSession s) {
                    if(ticket!=generation.get()) { s.close(); return; }
                    session=s;
                    try {
                        s.setRepeatingRequest(request.build(),new CameraCaptureSession.CaptureCallback() {
                            @Override public void onCaptureCompleted(CameraCaptureSession ds,CaptureRequest q,TotalCaptureResult result) {
                                if(ticket!=generation.get()) return;
                                captures++;
                                if (!logicalLensMatches(config,result)) {
                                    fail(device,ticket,"Объектив изменился. Повторно откройте камеру и соберите новую серию.");
                                }
                            }
                        },handler);
                        listener.opened(config);
                    } catch(Exception e) { fail(device,ticket,message(e)); }
                }
                @Override public void onConfigureFailed(CameraCaptureSession s) { s.close(); fail(device,ticket,"Не удалось открыть YUV"); }
            },handler);
        } catch(Exception e) { fail(device,ticket,message(e)); }
    }

    private static boolean logicalLensMatches(JSONObject config,TotalCaptureResult result) {
        if (Build.VERSION.SDK_INT<29) return true;
        String actual=result.get(CaptureResult.LOGICAL_MULTI_CAMERA_ACTIVE_PHYSICAL_ID);
        if(actual==null) return true;
        String old=config.optString("physical_id","");
        if(old.isEmpty()) {
            try { config.put("physical_id",actual); } catch(JSONException ignored) {}
            return true;
        }
        return actual.equals(old);
    }

    private void receive(ImageReader r,long ticket,int rotation) {
        long arrival=SystemClock.elapsedRealtimeNanos();
        try (Image image=r.acquireLatestImage()) {
            if (image==null || ticket!=generation.get()) return;
            if (arrival-lastFrame < 76_000_000L) return;
            lastFrame=arrival;
            int w=image.getWidth(),h=image.getHeight();
            Rect crop=image.getCropRect();
            if (crop.width()!=w || crop.height()!=h) {
                generation.incrementAndGet();
                close();
                listener.status("Камера вернула неподдерживаемый crop");
                return;
            }
            pack(image.getPlanes()[0],w,h,0);
            pack(image.getPlanes()[1],w/2,h/2,w*h);
            pack(image.getPlanes()[2],w/2,h/2,5*w*h/4);
            Mat i420=new Mat(h*3/2,w,CvType.CV_8UC1);
            try {
                i420.put(0,0,packed);
                listener.image(i420,rotation,image.getTimestamp(),arrival,captures);
            } finally { i420.release(); }
        } catch(Exception e) {
            if(ticket==generation.get()) listener.status("Обработка камеры: "+message(e));
        }
    }

    private void pack(Image.Plane plane,int w,int h,int offset) {
        ByteBuffer b=plane.getBuffer();
        int base=b.position(),stride=plane.getRowStride(),step=plane.getPixelStride();
        for(int y=0;y<h;y++) {
            if(step==1) {
                b.position(base+y*stride);
                b.get(packed,offset+y*w,w);
            } else for(int x=0;x<w;x++) packed[offset+y*w+x]=b.get(base+y*stride+x*step);
        }
    }
    private void fail(CameraDevice device,long ticket,String reason) {
        device.close();
        if(generation.compareAndSet(ticket,ticket+1)) {
            close();
            listener.status(reason);
        }
    }
    private void close() {
        if(session!=null) {session.close();session=null;}
        if(camera!=null) {camera.close();camera=null;}
        if(reader!=null) {reader.close();reader=null;}
    }
    private static int number(Integer v,int otherwise) {return v==null?otherwise:v;}
    private static boolean contains(int[] data,int key) {return data!=null && Arrays.stream(data).anyMatch(v->v==key);}
    static String message(Throwable t) {return t.getMessage()==null?t.getClass().getSimpleName():t.getMessage();}
}
