package io.github.devileyes.arlab;

import nu.pattern.OpenCV;
import org.json.*;
import org.opencv.calib3d.Calib3d;
import org.opencv.core.*;
import java.util.Random;

public final class CalibrationRegression {
    private static void require(boolean passed,String label) {
        if(!passed) throw new AssertionError(label);
        System.out.println("PASS "+label);
    }

    public static void main(String[] args) throws Exception {
        OpenCV.loadLocally();
        var truth=new CalibrationMath.Optics(480,640,550,546,235,327,new double[]{.045,-.012,0,0,0});
        var train=new JSONArray();
        var check=new JSONArray();
        Random random=new Random(1301);
        for(int i=0;i<36;i++) {
            double x=(i%3-1)*.135,y=((i/3)%3-1)*.17;
            double z=.40+.31*random.nextDouble();
            Point3[] object=CalibrationMath.square(.15,false);
            var project=projection(object,truth,new double[]{.28+random.nextDouble()*.5,
                -.55+random.nextDouble()*1.1,random.nextDouble()*.5},new double[]{x,y,z});
            JSONArray noisy=new JSONArray();
            for(int j=0;j<project.length();j++) {
                double offset= random.nextGaussian()*.06;
                if(i==7 && j==3) offset+=6;
                noisy.put(project.getDouble(j)+offset);
            }
            var sample=new JSONObject().put("corners",noisy).put("side_m",.15);
            (i<26?train:check).put(sample);
        }
        var input=new JSONObject().put("width",480).put("height",640).put("train",train).put("validation",check);
        var estimate=CalibrationMath.optimize(input,()->false);
        var fit=CalibrationMath.Optics.parse(estimate.getJSONObject("optics"));
        require(estimate.getBoolean("accepted"),"held-out calibration accepted");
        require(Math.abs(fit.fx()/truth.fx()-1)<.06 && Math.abs(fit.fy()/truth.fy()-1)<.06,"synthetic focal lengths within 6%");
        System.out.println("Held-out px baseline/candidate: "+estimate.getJSONObject("before")+" -> "+estimate.getJSONObject("after"));
        try {
            CalibrationMath.optimize(new JSONObject().put("width",480).put("height",640)
                .put("train",new JSONArray()).put("validation",new JSONArray()),()->false);
            throw new AssertionError("insufficient data accepted");
        } catch(IllegalArgumentException expected) {require(true,"insufficient set rejected");}
        try {
            CalibrationMath.optimize(input,()->true);
            throw new AssertionError("cancellation ignored");
        } catch(java.util.concurrent.CancellationException expected) {require(true,"cancellation");}

        Point3[] floor=CalibrationMath.square(.15,true);
        Point3[] wall={new Point3(.33,.47,.23),new Point3(.48,.47,.23),new Point3(.48,.32,.23),new Point3(.33,.32,.23)};
        // A proper OpenCV world-to-camera rotation with its centre above the floor.
        var rvec=new double[]{3.75,0,0};
        var c=new double[]{.09,1.55,2.2};
        double[] r=rotation(rvec);
        double[] t=new double[3];
        for(int i=0;i<3;i++) for(int j=0;j<3;j++) t[i]-=r[3*i+j]*c[j];
        // Compose a visibly supported floor + wall reference.
        var markers=new JSONArray().put(new JSONObject().put("id",4).put("corners",projection(floor,truth,rvec,t)))
            .put(new JSONObject().put("id",2).put("corners",projection(wall,truth,rvec,t)));
        JSONArray flat=new JSONArray();
        for(Point3 point:wall) flat.put(point.x).put(point.y).put(point.z);
        var solved=CalibrationMath.pose(markers,new JSONObject().put("2",flat),truth,4,.15,null);
        System.out.println("Synthetic pose: "+solved);
        require(solved.getBoolean("valid"),"known nonplanar measured map pose");
        var centre=CalibrationMath.doubles(solved.getJSONArray("center_m"),3);
        require(Math.abs(centre[0]-c[0])<1.6e-4 && Math.abs(centre[1]-c[1])<1.6e-4 &&
                Math.abs(centre[2]-c[2])<1.6e-4,"recover centre with tvec inversion");
        double[] recovered=CalibrationMath.doubles(solved.getJSONArray("w2c_rotation"),9);
        double trace=0;
        for(int i=0;i<9;i++) trace+=r[i]*recovered[i];
        require(Math.toDegrees(Math.acos(Math.max(-1,Math.min(1,(trace-1)*.5))))<=.01,"recover orientation within .01 deg");
        require(!CalibrationMath.pose(markers,new JSONObject(),truth,1,.15,null).getBoolean("valid"),
            "unknown/unconnected markers rejected");
        require(CalibrationMath.pose(markers,new JSONObject().put("2",flat),truth,4,.15,
            new JSONArray(new double[]{9.81*r[1],-9.81*r[4],-9.81*r[7]})).getBoolean("valid"),"floor agrees with gravity");
        require(!CalibrationMath.pose(markers,new JSONObject().put("2",flat),truth,4,.15,
            new JSONArray(new double[]{-9.81*r[1],9.81*r[4],9.81*r[7]})).getBoolean("valid"),"opposite gravity rejected");
        double[] nearer={.16,.65,.82};
        double[] displacement=new double[3];
        for(int i=0;i<3;i++) for(int j=0;j<3;j++) displacement[i]-=r[3*i+j]*nearer[j];
        var floorOnly=new JSONArray().put(new JSONObject().put("id",4)
            .put("corners",projection(floor,truth,rvec,displacement)));
        var floorPose=CalibrationMath.pose(floorOnly,new JSONObject(),truth,4,.15,null);
        require(floorPose.getBoolean("valid") && Math.abs(floorPose.getDouble("height_m")-.65)<1e-4,
            "single floor tag gives metric height");

    }

    private static double[] rotation(double[] values) {
        try(var m=new CalibrationMath.Mats()) {
            Mat r=m.keep(new Mat(3,1,CvType.CV_64F));
            r.put(0,0,values);
            Mat matrix=m.keep(new Mat());
            Calib3d.Rodrigues(r,matrix);
            double[] data=new double[9];
            matrix.get(0,0,data);
            return data;
        }
    }

    private static JSONArray projection(Point3[] points, CalibrationMath.Optics optics, double[] rvec,double[] tvec) {
        try(var m=new CalibrationMath.Mats()) {
            Mat r=m.keep(new Mat(3,1,CvType.CV_64F)),t=m.keep(new Mat(3,1,CvType.CV_64F));
            r.put(0,0,rvec);t.put(0,0,tvec);
            MatOfPoint2f uv=m.keep(new MatOfPoint2f());
            Calib3d.projectPoints(m.keep(new MatOfPoint3f(points)),r,t,optics.matrix(m),m.keep(new MatOfDouble(optics.d())),uv);
            JSONArray json=new JSONArray();
            for(Point p:uv.toArray()) json.put(p.x).put(p.y);
            return json;
        }
    }
}
