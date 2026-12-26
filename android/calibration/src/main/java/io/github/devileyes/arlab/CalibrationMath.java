package io.github.devileyes.arlab;

import java.util.ArrayList;
import java.util.Arrays;
import java.util.Comparator;
import java.util.HashSet;
import java.util.List;
import java.util.Set;
import java.util.concurrent.CancellationException;
import java.util.function.BooleanSupplier;
import org.json.*;
import org.opencv.calib3d.Calib3d;
import org.opencv.core.*;

final class CalibrationMath {
    private CalibrationMath() {}
    static final double MAX_POSE_RMS = 3.0;

    static final class Mats implements AutoCloseable {
        private final List<Mat> mats = new ArrayList<>();
        <T extends Mat> T keep(T m) { mats.add(m); return m; }
        @Override public void close() { for (Mat mat : mats) mat.release(); }
    }

    record Optics(int w, int h, double fx, double fy, double cx, double cy, double[] d) {
        static Optics parse(JSONObject data) throws JSONException {
            int w = data.getInt("width"), h = data.getInt("height");
            double fx = data.getDouble("fx"), fy = data.getDouble("fy");
            double cx = data.getDouble("cx"), cy = data.getDouble("cy");
            double[] d = doubles(data.getJSONArray("distortion"), 5);
            Optics optics = new Optics(w, h, fx, fy, cx, cy, d);
            if (!optics.valid()) throw new IllegalArgumentException("Недопустимые параметры оптики");
            return optics;
        }
        boolean valid() {
            int max = Math.max(w, h);
            return w >= 100 && h >= 100 && w <= 4096 && h <= 4096 &&
                Double.isFinite(fx) && Double.isFinite(fy) &&
                fx >= 0.25 * max && fy >= 0.25 * max && fx <= 5.0 * max && fy <= 5.0 * max &&
                fx / fy > 0.7 && fx / fy < 1.4 && cx > w * .15 && cx < w * .85 &&
                cy > h * .15 && cy < h * .85 &&
                Arrays.stream(d).allMatch(v -> Double.isFinite(v) && Math.abs(v) <= 1.5);
        }
        Mat matrix(Mats memory) {
            Mat k = memory.keep(Mat.eye(3, 3, CvType.CV_64F));
            k.put(0, 0, fx, 0, cx, 0, fy, cy, 0, 0, 1);
            return k;
        }
        JSONObject json() throws JSONException {
            return new JSONObject().put("width", w).put("height", h).put("fx", fx).put("fy", fy)
                .put("cx", cx).put("cy", cy).put("distortion", new JSONArray(d));
        }
        Optics rectified() {
            double f = Math.max(fx, fy);
            return new Optics(w, h, f, f, w * .5, h * .5, new double[5]);
        }
    }

    static double[] doubles(JSONArray a, int n) throws JSONException {
        if (a.length() != n) throw new IllegalArgumentException("Неверное число координат");
        double[] result = new double[n];
        for (int i=0; i<n; i++) {
            result[i] = a.getDouble(i);
            if (!Double.isFinite(result[i])) throw new IllegalArgumentException("Нечисловая координата");
        }
        return result;
    }

    static Point[] pixels(JSONArray marker) throws JSONException {
        double[] p = doubles(marker, 8);
        Point[] result = new Point[4];
        for (int i=0; i<4; i++) result[i] = new Point(p[2*i], p[2*i+1]);
        return result;
    }

    static Point3[] square(double side, boolean floor) {
        if (!(side >= .025 && side <= .8)) throw new IllegalArgumentException("Сторона репера вне 0.025–0.8 м");
        double a=side*.5;
        if (floor) return new Point3[]{new Point3(-a,0,-a),new Point3(a,0,-a),new Point3(a,0,a),new Point3(-a,0,a)};
        return new Point3[]{new Point3(-a,a,0),new Point3(a,a,0),new Point3(a,-a,0),new Point3(-a,-a,0)};
    }

    private record Sample(Point[] pixels, Point3[] target, double x, double y, double span, double slant) {}
    private record Errors(double median, double rms, double p95, double[] values) {
        JSONObject json() throws JSONException {
            return new JSONObject().put("median_px",median).put("rms_px",rms).put("p95_px",p95)
                .put("corners",values.length);
        }
    }

    static JSONObject optimize(JSONObject request, BooleanSupplier canceled) throws JSONException {
        int w=request.getInt("width"), h=request.getInt("height");
        List<Sample> train = samples(request.getJSONArray("train"), w, h);
        List<Sample> valid = samples(request.getJSONArray("validation"), w, h);
        if (train.size()<15 || valid.size()<5)
            throw new IllegalArgumentException("Нужно не менее 15 разных обучающих и 5 отдельных контрольных кадров");
        Set<String> cells = new HashSet<>();
        double min = Double.POSITIVE_INFINITY, max=0, slant=0;
        for (Sample s:train) {
            cells.add((int)(s.x*3) + ":" + (int)(s.y*3));
            min=Math.min(min,s.span); max=Math.max(max,s.span); slant=Math.max(slant,s.slant);
        }
        if (cells.size()<5 || max / min < 1.35 || slant<1.17)
            throw new IllegalArgumentException("Нужны центр и края кадра, разные расстояния и наклон листа");
        check(canceled);
        Optics baseline = request.has("baseline") ? Optics.parse(request.getJSONObject("baseline")) :
            new Optics(w,h,Math.max(w,h)*.82,Math.max(w,h)*.82,w*.5,h*.5,new double[5]);
        if (baseline.w!=w || baseline.h!=h) throw new IllegalArgumentException("Базовый профиль для другого кадра");
        Optics first = fit(train, baseline);
        check(canceled);
        List<Sample> inliers = new ArrayList<>();
        double[] residuals = new double[train.size()];
        for (int i=0;i<train.size();i++) residuals[i]=summary(residual(train.get(i),first)).rms;
        double[] ordered = residuals.clone();
        Arrays.sort(ordered);
        double cutoff=Math.max(1.25, ordered[ordered.length/2]*2.75);
        for (int i=0;i<train.size();i++) if (residuals[i]<=cutoff) inliers.add(train.get(i));
        if (inliers.size()<12) throw new IllegalArgumentException("Слишком много выбросов");
        Optics fit = inliers.size()==train.size()? first : fit(inliers,first);
        check(canceled);
        List<Sample> subset = new ArrayList<>();
        for (int i=0;i<inliers.size();i++) if (i%4!=0) subset.add(inliers.get(i));
        Optics repeat = fit(subset, fit);
        double sensitivity=Math.max(Math.abs(repeat.fx/fit.fx-1),Math.abs(repeat.fy/fit.fy-1));
        if (sensitivity>.18) throw new IllegalArgumentException("Оптика нестабильна при исключении части кадров");
        check(canceled);
        Errors before=errors(valid,baseline), after=errors(valid,fit);
        boolean accepted=after.rms<=Math.max(before.rms*1.03,before.rms+.12)
                && after.p95<=Math.max(before.p95*1.05,before.p95+.25)
                && after.median<=Math.max(before.median*1.05,before.median+.15)
                && after.rms<=2.5;
        return new JSONObject().put("accepted",accepted).put("reason",accepted?"Контрольная серия пройдена":"Контрольные метрики не прошли порог")
            .put("optics",fit.json()).put("rectified",fit.rectified().json())
            .put("baseline",baseline.json()).put("before",before.json()).put("after",after.json())
            .put("train",train.size()).put("inliers",inliers.size()).put("validation",valid.size())
            .put("coverage_cells",cells.size()).put("focal_subset_sensitivity",sensitivity);
    }

    private static void check(BooleanSupplier canceled) {
        if (canceled.getAsBoolean()) throw new CancellationException();
    }

    private static List<Sample> samples(JSONArray collection,int w,int h) throws JSONException {
        if(collection.length()>100) throw new IllegalArgumentException("Слишком много кадров");
        List<Sample> accepted = new ArrayList<>();
        for (int i=0;i<collection.length();i++) {
            JSONObject s=collection.getJSONObject(i);
            Point[] p=pixels(s.getJSONArray("corners"));
            double x=0,y=0,min=Double.POSITIVE_INFINITY,max=0;
            boolean inside=true;
            for (int j=0;j<4;j++) {
                x+=p[j].x/(4*w); y+=p[j].y/(4*h);
                inside &= p[j].x >= 4 && p[j].x < w-4 && p[j].y >= 4 && p[j].y < h-4;
                double length=Math.hypot(p[j].x-p[(j+1)%4].x,p[j].y-p[(j+1)%4].y);
                min=Math.min(min,length); max=Math.max(max,length);
            }
            if (!inside || min<22 || max/min>3) continue;
            Sample sample=new Sample(p,square(s.getDouble("side_m"),false),x,y,max,max/min);
            boolean duplicate=false;
            for (Sample prev:accepted) {
                double offset=0;
                for (int j=0;j<4;j++) offset+=Math.hypot(p[j].x-prev.pixels[j].x,p[j].y-prev.pixels[j].y);
                if (offset/4<9) { duplicate=true; break; }
            }
            if (!duplicate) accepted.add(sample);
        }
        return accepted;
    }

    private static Optics fit(List<Sample> samples, Optics prior) {
        try (Mats memory=new Mats()) {
            List<Mat> object = new ArrayList<>(), image = new ArrayList<>();
            for (Sample sample:samples) {
                object.add(memory.keep(new MatOfPoint3f(sample.target)));
                image.add(memory.keep(new MatOfPoint2f(sample.pixels)));
            }
            Mat k=prior.matrix(memory);
            Mat d=memory.keep(new MatOfDouble(prior.d));
            List<Mat> r=new ArrayList<>(),t=new ArrayList<>();
            try {
                Calib3d.calibrateCamera(object,image,new Size(prior.w,prior.h),k,d,r,t,
                    Calib3d.CALIB_USE_INTRINSIC_GUESS|Calib3d.CALIB_FIX_K3|Calib3d.CALIB_ZERO_TANGENT_DIST,
                    new TermCriteria(TermCriteria.COUNT|TermCriteria.EPS,45,1e-8));
                double[] coeff=new double[5];
                d.get(0,0,coeff);
                Optics value=new Optics(prior.w,prior.h,k.get(0,0)[0],k.get(1,1)[0],k.get(0,2)[0],k.get(1,2)[0],coeff);
                if (!value.valid()) throw new IllegalArgumentException("Оценка оптики вне физических границ");
                return value;
            } finally { r.forEach(Mat::release);t.forEach(Mat::release); }
        }
    }

    private static double[] residual(Sample sample, Optics optics) throws JSONException {
        try (Mats memory=new Mats()) {
            MatOfPoint3f world=memory.keep(new MatOfPoint3f(sample.target));
            MatOfPoint2f image=memory.keep(new MatOfPoint2f(sample.pixels));
            Mat k=optics.matrix(memory);
            MatOfDouble d=memory.keep(new MatOfDouble(optics.d));
            Mat r=memory.keep(new Mat()),t=memory.keep(new Mat());
            if (!Calib3d.solvePnP(world,image,k,d,r,t,false,Calib3d.SOLVEPNP_ITERATIVE))
                throw new IllegalArgumentException("Не удалось восстановить контрольную позу");
            return reprojection(world,sample.pixels,k,d,r,t,memory,null);
        }
    }
    private static Errors errors(List<Sample> samples,Optics k) throws JSONException {
        double[] px=new double[samples.size()*4];
        for (int i=0;i<samples.size();i++) System.arraycopy(residual(samples.get(i),k),0,px,4*i,4);
        return summary(px);
    }

    static Errors summary(double[] v) {
        double[] s=v.clone();
        Arrays.sort(s);
        double squareSum=0;
        for(double error:s) squareSum+=error*error;
        return new Errors((s[s.length/2]+s[(s.length-1)/2])*.5,
            Math.sqrt(squareSum/s.length),
            s[Math.max(0,(int)Math.ceil(s.length*.95)-1)],s);
    }

    private static double[] reprojection(MatOfPoint3f world,Point[] pixels,Mat k,MatOfDouble d,Mat r,Mat t,Mats memory,JSONArray xy) throws JSONException {
        MatOfPoint2f output=memory.keep(new MatOfPoint2f());
        Calib3d.projectPoints(world,r,t,k,d,output);
        Point[] projected=output.toArray();
        double[] err=new double[pixels.length];
        for (int i=0;i<err.length;i++) {
            err[i]=Math.hypot(projected[i].x-pixels[i].x,projected[i].y-pixels[i].y);
            if (xy!=null) xy.put(projected[i].x).put(projected[i].y);
        }
        return err;
    }

    static JSONObject pose(JSONArray markers,JSONObject map,Optics optics,int floorId,double floorSide,JSONArray gravity) throws JSONException {
        List<Point3> object=new ArrayList<>();
        List<Point> image=new ArrayList<>();
        JSONArray used=new JSONArray();
        for (int i=0;i<markers.length();i++) {
            JSONObject marker=markers.getJSONObject(i);
            int id=marker.getInt("id");
            JSONArray coords=map.optJSONArray(Integer.toString(id));
            if (coords==null && id!=floorId) continue;
            Point3[] points;
            if (id==floorId) points=square(floorSide,true);
            else {
                double[] xyz=doubles(coords,12);
                points=new Point3[4];
                for (int j=0;j<4;j++) points[j]=new Point3(xyz[j*3],xyz[j*3+1],xyz[j*3+2]);
            }
            object.addAll(Arrays.asList(points));
            image.addAll(Arrays.asList(pixels(marker.getJSONArray("corners"))));
            used.put(id);
        }
        if (object.size()<4) return new JSONObject().put("valid",false).put("reason","Нет привязанного репера");
        try (Mats memory=new Mats()) {
            Point3[] points=object.toArray(new Point3[0]);
            Point[] observed=image.toArray(new Point[0]);
            MatOfPoint3f world=memory.keep(new MatOfPoint3f(points));
            MatOfPoint2f sensor=memory.keep(new MatOfPoint2f(observed));
            Mat k=optics.matrix(memory);
            MatOfDouble distortion=memory.keep(new MatOfDouble(optics.d));
            List<Pose> choices=new ArrayList<>();
            Mat r=memory.keep(new Mat()),t=memory.keep(new Mat());
            if (planar(points)) {
                List<Mat> rotations=new ArrayList<>(),translations=new ArrayList<>();
                try {
                    Calib3d.solvePnPGeneric(world,sensor,k,distortion,rotations,translations,false,Calib3d.SOLVEPNP_IPPE);
                    for(int i=0;i<rotations.size();i++) {
                        Pose p=readPose(world,points,observed,k,distortion,rotations.get(i),translations.get(i),memory);
                        if(p!=null) choices.add(p);
                    }
                } finally { rotations.forEach(Mat::release); translations.forEach(Mat::release); }
            } else {
                Mat inliers=memory.keep(new Mat());
                if (Calib3d.solvePnPRansac(world,sensor,k,distortion,r,t,false,60,3f,.99,inliers,Calib3d.SOLVEPNP_EPNP)
                        && inliers.rows()>=Math.max(6,points.length*3/4)) {
                    int[] indices=new int[inliers.rows()];
                    inliers.get(0,0,indices);
                    Point3[] subset3=new Point3[indices.length];
                    Point[] subset2=new Point[indices.length];
                    for (int j=0;j<indices.length;j++) { subset3[j]=points[indices[j]];subset2[j]=observed[indices[j]]; }
                    MatOfPoint3f fixed=memory.keep(new MatOfPoint3f(subset3));
                    Calib3d.solvePnPRefineLM(fixed,memory.keep(new MatOfPoint2f(subset2)),k,distortion,r,t);
                    Pose p=readPose(world,points,observed,k,distortion,r,t,memory);
                    if(p!=null && p.errors.rms<=MAX_POSE_RMS) choices.add(p);
                }
                if (choices.isEmpty() && Calib3d.solvePnP(world,sensor,k,distortion,r,t,false,Calib3d.SOLVEPNP_SQPNP)) {
                    // Small measured maps can defeat minimal RANSAC subsets.
                    // Keep the all-point fallback only if cheirality and the full residual agree.
                    Calib3d.solvePnPRefineLM(world,sensor,k,distortion,r,t);
                    Pose p=readPose(world,points,observed,k,distortion,r,t,memory);
                    if (p!=null && p.errors.rms<=MAX_POSE_RMS) choices.add(p);
                }
            }
            if (choices.isEmpty()) return new JSONObject().put("valid",false).put("reason","PnP не прошёл проверку геометрии");
            choices.sort(Comparator.comparingDouble(p->p.errors.rms));
            Pose best=choices.get(0);
            if (choices.size()>1) {
                Pose alternative=choices.get(1);
                if (alternative.errors.rms-best.errors.rms<.22 && distance(best.center,alternative.center)>.04)
                    return new JSONObject().put("valid",false).put("reason","Неоднозначная плоская поза. Измените наклон");
            }
            if (!(best.errors.rms<=MAX_POSE_RMS && best.center[1]>.02 && best.center[1]<20))
                return new JSONObject().put("valid",false).put("reason","Высота или репроекция вне границ");
            double upAgreement=Double.NaN;
            if (gravity!=null) {
                double[] g=doubles(gravity,3);
                double l=Math.sqrt(dot(g,g));
                if (l>1) upAgreement=(best.rows[1]*g[0]-best.rows[4]*g[1]-best.rows[7]*g[2])/l;
                if (Double.isFinite(upAgreement)&&upAgreement<.75)
                    return new JSONObject().put("valid",false).put("reason","Нормаль пола расходится с гравитацией");
            }
            return new JSONObject().put("valid",true).put("center_m",new JSONArray(best.center))
                .put("w2c_rotation",new JSONArray(best.rows)).put("height_m",best.center[1])
                .put("projected_raw",best.predicted).put("used_ids",used)
                .put("gravity_dot",Double.isFinite(upAgreement)?upAgreement:JSONObject.NULL)
                .put("quality",best.errors.json());
        }
    }
    private record Pose(double[] center,double[] rows,Errors errors,JSONArray predicted) {}

    private static Pose readPose(MatOfPoint3f world,Point3[] points,Point[] observed,Mat k,MatOfDouble d,Mat r,Mat t,Mats memory) throws JSONException {
        Mat rotation=memory.keep(new Mat());
        Calib3d.Rodrigues(r,rotation);
        double[] rows=new double[9], offset=new double[3],center=new double[3];
        rotation.get(0,0,rows);t.get(0,0,offset);
        for (Point3 p:points) if (!(rows[6]*p.x+rows[7]*p.y+rows[8]*p.z+offset[2]>.01)) return null;
        for(int i=0;i<3;i++) center[i]=-(rows[i]*offset[0]+rows[3+i]*offset[1]+rows[6+i]*offset[2]);
        JSONArray predicted=new JSONArray();
        Errors err=summary(reprojection(world,observed,k,d,r,t,memory,predicted));
        if (!Double.isFinite(err.rms)) return null;
        return new Pose(center,rows,err,predicted);
    }
    private static boolean planar(Point3[] p) {
        Point3 a=sub(p[1],p[0]),b=sub(p[3],p[0]);
        double[] n={a.y*b.z-a.z*b.y,a.z*b.x-a.x*b.z,a.x*b.y-a.y*b.x};
        double norm=Math.sqrt(dot(n,n));
        if (norm<1e-8) return false;
        for (Point3 q:p) {
            Point3 d=sub(q,p[0]);
            if (Math.abs(n[0]*d.x+n[1]*d.y+n[2]*d.z)>norm*.008) return false;
        }
        return true;
    }
    private static Point3 sub(Point3 a,Point3 b) { return new Point3(a.x-b.x,a.y-b.y,a.z-b.z); }
    private static double dot(double[] a,double[] b) { double s=0;for(int i=0;i<a.length;i++)s+=a[i]*b[i];return s; }
    private static double distance(double[] a,double[] b) { return Math.sqrt(Math.pow(a[0]-b[0],2)+Math.pow(a[1]-b[1],2)+Math.pow(a[2]-b[2],2)); }
}
