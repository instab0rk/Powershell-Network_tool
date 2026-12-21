// The number work behind the maps: interpolation, signal prediction, placement search and
// turning values into colours. C# 5, ASCII only. All positions are in floor-plan pixels.
using System;
using System.Collections.Generic;
using System.Drawing;
using System.Drawing.Imaging;
using System.Runtime.InteropServices;
using System.Threading;

namespace WifiMap {

public class WallSet {
    public double[] X1 = new double[0], Y1 = new double[0], X2 = new double[0], Y2 = new double[0], Loss = new double[0];

    static double Side(double ax, double ay, double bx, double by, double px, double py) { return (bx - ax) * (py - ay) - (by - ay) * (px - ax); }

    // Distance from a point to the nearest wall.
    public double Nearest(double x, double y) {
        double best = double.MaxValue;
        for (int i = 0; i < X1.Length; i++) {
            double dx = X2[i] - X1[i], dy = Y2[i] - Y1[i], l = dx * dx + dy * dy;
            double t = l > 0 ? Math.Max(0, Math.Min(1, ((x - X1[i]) * dx + (y - Y1[i]) * dy) / l)) : 0;
            double ex = x - X1[i] - t * dx, ey = y - Y1[i] - t * dy;
            best = Math.Min(best, Math.Sqrt(ex * ex + ey * ey));
        }
        return best;
    }

    // Total loss (dB) of the walls that the straight line a-b goes through. A line exactly
    // through the joint of two walls counts one of them.
    public double Between(double ax, double ay, double bx, double by) {
        double sum = 0;
        double minX = Math.Min(ax, bx), maxX = Math.Max(ax, bx), minY = Math.Min(ay, by), maxY = Math.Max(ay, by);
        for (int i = 0; i < X1.Length; i++) {
            if (Math.Max(X1[i], X2[i]) < minX || Math.Min(X1[i], X2[i]) > maxX || Math.Max(Y1[i], Y2[i]) < minY || Math.Min(Y1[i], Y2[i]) > maxY) continue;
            bool s1 = Side(ax, ay, bx, by, X1[i], Y1[i]) > 0, s2 = Side(ax, ay, bx, by, X2[i], Y2[i]) > 0;
            if (s1 == s2) continue;
            bool s3 = Side(X1[i], Y1[i], X2[i], Y2[i], ax, ay) > 0, s4 = Side(X1[i], Y1[i], X2[i], Y2[i], bx, by) > 0;
            if (s3 != s4) sum += Loss[i];
        }
        return sum;
    }
}

public class Model {
    public double At1m = -20;           // expected dBm one metre from the access point
    public double Exponent = 2.2;       // how fast the signal drops with distance
    public double WallScale = 1;        // multiplies the wall losses (from calibration)
    public double MetersPerPixel = 0.02;
    public double Rssi(WallSet w, double ax, double ay, double x, double y) {
        double d = Math.Sqrt((ax - x) * (ax - x) + (ay - y) * (ay - y)) * MetersPerPixel;
        if (d < 0.5) d = 0.5;
        return At1m - 10 * Exponent * Math.Log10(d) - WallScale * w.Between(ax, ay, x, y);
    }
}

// Expected real speed for one device that has the air to itself.
public class SpeedModel {
    public int Generation = 6;          // Wi-Fi 5, 6 or 7
    public int Streams = 2;             // antennas of the client: 2 in nearly every phone and laptop
    public double UplinkMbps = 500;
    // signal-to-noise a rate step needs (dB, with 3 dB reserve) and its rate for 80 MHz and one stream
    static readonly double[] Snr = { 5, 8, 12, 14, 18, 21, 23, 28, 32, 34, 37, 39, 42, 45 };
    static readonly double[] Rate = { 36, 72, 108, 144, 216, 288, 324, 360, 432, 480, 540, 600, 648, 721 };
    const double Real = 0.65;           // what is left for data after Wi-Fi's own traffic
    int Steps { get { return Generation >= 7 ? 14 : (Generation == 6 ? 12 : 10); } }
    static double Noise(int width) { return -174 + 10 * Math.Log10(width * 1e6) + 7; }
    double Factor(int width) { return Streams * Real * (Generation <= 5 ? 0.9 : 1) * width / 80.0; }
    public double Mbps(double rssi, int width) {
        double s = rssi - Noise(width); int n = Steps;
        if (s < Snr[0]) return 0;
        for (int i = 1; i < n; i++) if (s < Snr[i]) return Factor(width) * (Rate[i - 1] + (Rate[i] - Rate[i - 1]) * (s - Snr[i - 1]) / (Snr[i] - Snr[i - 1]));
        return Factor(width) * Rate[n - 1];
    }
    // Weakest signal that gives this speed. 0 when it is out of reach.
    public double NeedDbm(double mbps, int width) {
        if (Mbps(-20, width) < mbps) return 0;
        double lo = -110, hi = -20;
        for (int i = 0; i < 40; i++) { double m = (lo + hi) / 2; if (Mbps(m, width) >= mbps) hi = m; else lo = m; }
        return hi;
    }
    public double Share(double rssi, int width) { return Math.Min(100, 100 * Mbps(rssi, width) / UplinkMbps); }
    public float[] ShareField(float[] dbm, int width) {
        float[] o = new float[dbm.Length];
        for (int i = 0; i < o.Length; i++) o[i] = float.IsNaN(dbm[i]) ? float.NaN : (float)Share(dbm[i], width);
        return o;
    }
}

public class PlanJob {
    // input
    public WallSet Walls = new WallSet();
    public Model Model = new Model();
    public double[] CellX, CellY;           // places that need coverage
    public double[] CandX, CandY;           // places where an access point may be put
    public double[] FixedX = new double[0], FixedY = new double[0];     // access points that stay
    public double[] FixedRssi = new double[0];      // known signal per cell of the locked access point
    public double Target = -67;
    public double Goal = 0.95;              // stop when this share of the cells is covered
    public int MaxAps = 6;
    // output
    public readonly List<int> Picked = new List<int>();
    public double Coverage;
    public volatile int Progress;
    public volatile bool Done;
    public volatile bool Cancel;
    public volatile string Error = "";

    double Score(double rssi) {             // 0 .. 1, reaches 1 a little above the target
        double s = (rssi - (Target - 15)) / 18.0;
        if (s <= 0) return 0; if (s >= 1) s = 1;
        return rssi >= Target ? 0.75 + 0.25 * s : 0.75 * s * s;
    }
    double Total(float[][] m, double[] best, int c) {
        double t = 0; float[] row = m[c];
        for (int i = 0; i < best.Length; i++) t += Score(Math.Max(best[i], row[i]));
        return t;
    }
    double Covered(double[] best) { int n = 0; for (int i = 0; i < best.Length; i++) if (best[i] >= Target) n++; return best.Length == 0 ? 0 : (double)n / best.Length; }
    double[] BestOf(float[][] m, double[] fixedBest, List<int> picks, int skip) {
        double[] b = (double[])fixedBest.Clone();
        for (int p = 0; p < picks.Count; p++) { if (p == skip) continue; float[] r = m[picks[p]]; for (int i = 0; i < b.Length; i++) if (r[i] > b[i]) b[i] = r[i]; }
        return b;
    }

    public void Run() {
        try {
            int nc = CellX.Length, na = CandX.Length;
            float[][] m = new float[na][];
            for (int a = 0; a < na; a++) {
                if (Cancel) return;
                float[] r = new float[nc];
                for (int i = 0; i < nc; i++) r[i] = (float)Model.Rssi(Walls, CandX[a], CandY[a], CellX[i], CellY[i]);
                m[a] = r; Progress = 70 * (a + 1) / Math.Max(1, na);
            }
            double[] fixedBest = new double[nc];
            for (int i = 0; i < nc; i++) { fixedBest[i] = FixedRssi.Length == nc ? FixedRssi[i] : -200; for (int f = 0; f < FixedX.Length; f++) fixedBest[i] = Math.Max(fixedBest[i], Model.Rssi(Walls, FixedX[f], FixedY[f], CellX[i], CellY[i])); }
            double[] best = (double[])fixedBest.Clone();
            while (Covered(best) < Goal && Picked.Count < MaxAps && na > 0) {
                if (Cancel) return;
                int top = -1; double topScore = -1;
                for (int a = 0; a < na; a++) { double t = Total(m, best, a); if (t > topScore) { topScore = t; top = a; } }
                Picked.Add(top);
                // after each new access point, let every one of them move to a better place
                for (int round = 0; round < 4; round++) {
                    bool moved = false;
                    for (int p = 0; p < Picked.Count; p++) {
                        if (Cancel) return;
                        double[] rest = BestOf(m, fixedBest, Picked, p);
                        double cur = Total(m, rest, Picked[p]); int to = Picked[p];
                        for (int a = 0; a < na; a++) { double t = Total(m, rest, a); if (t > cur + 1e-6) { cur = t; to = a; } }
                        if (to != Picked[p]) { Picked[p] = to; moved = true; }
                    }
                    if (!moved) break;
                }
                best = BestOf(m, fixedBest, Picked, -1);
                Progress = Math.Min(99, 70 + 30 * Picked.Count / Math.Max(1, MaxAps));
            }
            Coverage = Covered(best);
        } catch (Exception ex) { Error = ex.Message; }
        finally { Progress = 100; Done = true; }
    }
    public void Start() { Thread t = new Thread(Run); t.IsBackground = true; t.Start(); }
}

public static class HeatEngine {
    // Inverse-distance weighting. Cells further than radius from every sample become NaN.
    public static float[] Interpolate(double[] xs, double[] ys, double[] vs, int gw, int gh, double w, double h, double radius, double power) {
        float[] o = new float[gw * gh]; double r2 = radius * radius, soft = radius * radius * 0.0009;
        for (int gy = 0; gy < gh; gy++) for (int gx = 0; gx < gw; gx++) {
            double px = (gx + 0.5) * w / gw, py = (gy + 0.5) * h / gh, num = 0, den = 0;
            for (int i = 0; i < xs.Length; i++) {
                double dx = px - xs[i], dy = py - ys[i], d2 = dx * dx + dy * dy;
                if (d2 > r2) continue;
                double edge = 1 - d2 / r2;                       // smooth to zero at the radius: no hard steps
                double k = edge * edge / (power == 2 ? d2 + soft : Math.Pow(d2 + soft, power / 2));
                num += k * vs[i]; den += k;
            }
            o[gy * gw + gx] = den > 0 ? (float)(num / den) : float.NaN;
        }
        return o;
    }

    public static float[] Predict(WallSet walls, Model m, double ax, double ay, int gw, int gh, double w, double h) {
        float[] o = new float[gw * gh];
        for (int gy = 0; gy < gh; gy++) for (int gx = 0; gx < gw; gx++)
            o[gy * gw + gx] = (float)m.Rssi(walls, ax, ay, (gx + 0.5) * w / gw, (gy + 0.5) * h / gh);
        return o;
    }

    // Strongest value per cell. NaN counts as "nothing here".
    public static float[] Max(float[][] layers) {
        float[] o = (float[])layers[0].Clone();
        for (int l = 1; l < layers.Length; l++) for (int i = 0; i < o.Length; i++) if (float.IsNaN(o[i]) || layers[l][i] > o[i]) o[i] = layers[l][i];
        return o;
    }
    // Which layer is strongest per cell (0, 1, 2 ..), NaN where all are below floor.
    public static float[] ArgMax(float[][] layers, float floor) {
        float[] o = new float[layers[0].Length];
        for (int i = 0; i < o.Length; i++) {
            float top = floor; o[i] = float.NaN;
            for (int l = 0; l < layers.Length; l++) if (layers[l][i] >= top) { top = layers[l][i]; o[i] = l; }
        }
        return o;
    }
    public static float[] CountAbove(float[][] layers, float limit) {
        float[] o = new float[layers[0].Length];
        for (int i = 0; i < o.Length; i++) { int n = 0; bool any = false; for (int l = 0; l < layers.Length; l++) { if (!float.IsNaN(layers[l][i])) any = true; if (layers[l][i] >= limit) n++; } o[i] = any ? n : float.NaN; }
        return o;
    }
    // Blanks cells outside every rectangle (x, y, w, h in pixels).
    public static void Mask(float[] v, int gw, int gh, double w, double h, double[] rx, double[] ry, double[] rw, double[] rh) {
        if (rx.Length == 0) return;
        for (int gy = 0; gy < gh; gy++) for (int gx = 0; gx < gw; gx++) {
            double px = (gx + 0.5) * w / gw, py = (gy + 0.5) * h / gh; bool inside = false;
            for (int i = 0; i < rx.Length && !inside; i++) inside = px >= rx[i] && px <= rx[i] + rw[i] && py >= ry[i] && py <= ry[i] + rh[i];
            if (!inside) v[gy * gw + gx] = float.NaN;
        }
    }
    // {share >= limits[0], share >= limits[1], .., lowest value, average, cells}
    public static double[] Stats(float[] v, double[] limits) {
        double[] o = new double[limits.Length + 3]; double min = double.MaxValue, sum = 0; int n = 0;
        for (int i = 0; i < v.Length; i++) { if (float.IsNaN(v[i])) continue; n++; sum += v[i]; if (v[i] < min) min = v[i]; for (int k = 0; k < limits.Length; k++) if (v[i] >= limits[k]) o[k]++; }
        if (n > 0) { for (int k = 0; k < limits.Length; k++) o[k] /= n; o[limits.Length] = min; o[limits.Length + 1] = sum / n; }
        o[limits.Length + 2] = n;
        return o;
    }
    public static int LowestCell(float[] v) { int at = -1; for (int i = 0; i < v.Length; i++) if (!float.IsNaN(v[i]) && (at < 0 || v[i] < v[at])) at = i; return at; }

    public static Color Ramp(double v, double[] stops, int[] rgb) {
        int n = stops.Length;
        if (v <= stops[0]) return Color.FromArgb(255, Color.FromArgb(rgb[0]));
        for (int i = 1; i < n; i++) if (v <= stops[i]) {
            double f = (v - stops[i - 1]) / (stops[i] - stops[i - 1]);
            Color a = Color.FromArgb(rgb[i - 1]), b = Color.FromArgb(rgb[i]);
            return Color.FromArgb(255, (int)(a.R + f * (b.R - a.R)), (int)(a.G + f * (b.G - a.G)), (int)(a.B + f * (b.B - a.B)));
        }
        return Color.FromArgb(255, Color.FromArgb(rgb[n - 1]));
    }
    // Values to a small picture that is drawn scaled up. stepped: whole numbers index the colours.
    public static Bitmap Paint(float[] v, int gw, int gh, double[] stops, int[] rgb, bool stepped) {
        int[] px = new int[gw * gh];
        for (int i = 0; i < px.Length; i++) {
            if (float.IsNaN(v[i])) continue;
            Color c = stepped ? Color.FromArgb(rgb[Math.Min(rgb.Length - 1, (int)v[i])]) : Ramp(v[i], stops, rgb);
            px[i] = unchecked((int)0xFF000000) | (c.R << 16) | (c.G << 8) | c.B;
        }
        Bitmap b = new Bitmap(gw, gh, PixelFormat.Format32bppPArgb);
        BitmapData d = b.LockBits(new Rectangle(0, 0, gw, gh), ImageLockMode.WriteOnly, PixelFormat.Format32bppPArgb);
        try { for (int y = 0; y < gh; y++) Marshal.Copy(px, y * gw, IntPtr.Add(d.Scan0, y * d.Stride), gw); } finally { b.UnlockBits(d); }
        return b;
    }

    // Many round markers in one call (a long walk has a thousand of them).
    public static void Dots(Graphics g, float[] xs, float[] ys, int[] rgb, float size, Color rim) {
        using (SolidBrush b = new SolidBrush(Color.Black)) using (Pen p = new Pen(rim, 1))
            for (int i = 0; i < xs.Length; i++) {
                b.Color = Color.FromArgb(255, Color.FromArgb(rgb[i]));
                g.FillEllipse(b, xs[i] - size / 2, ys[i] - size / 2, size, size);
                g.DrawEllipse(p, xs[i] - size / 2, ys[i] - size / 2, size, size);
            }
    }

    // Measured values where there are any, the prediction elsewhere.
    public static float[] Overlay(float[] predicted, float[] measured) {
        float[] o = (float[])predicted.Clone();
        for (int i = 0; i < o.Length; i++) if (!float.IsNaN(measured[i])) o[i] = measured[i];
        return o;
    }

    // Fits rssi = A - n * 10 log10(d) - k * wall to measured points. Every transmitter (group) has
    // its own strength A; n and k belong to the building and are shared. The start values (n0,
    // k = 1) pull weakly, so a few points or a building without walls cannot give wild answers.
    // Returns {n, k, typical error in dB, A of group 0, A of group 1, ..}.
    public static double[] Calibrate(double[] dist, double[] wall, double[] rssi, int[] group, int groups, double n0) {
        int m = dist.Length;
        double[] f = new double[m], cnt = new double[groups], mf = new double[groups], mw = new double[groups], mr = new double[groups];
        for (int i = 0; i < m; i++) { f[i] = 10 * Math.Log10(Math.Max(0.5, dist[i])); int g = group[i]; cnt[g]++; mf[g] += f[i]; mw[g] += wall[i]; mr[g] += rssi[i]; }
        for (int g = 0; g < groups; g++) if (cnt[g] > 0) { mf[g] /= cnt[g]; mw[g] /= cnt[g]; mr[g] /= cnt[g]; }
        double pn = 60, pk = 60;                                // strength of the start values
        double aa = pn, ab = 0, bb = pk, ar = pn * n0, br = pk;
        for (int i = 0; i < m; i++) {
            int g = group[i]; double x = f[i] - mf[g], w = wall[i] - mw[g], r = mr[g] - rssi[i];
            aa += x * x; ab += x * w; bb += w * w; ar += x * r; br += w * r;
        }
        double det = aa * bb - ab * ab;
        double n = Math.Max(1.5, Math.Min(5, (ar * bb - ab * br) / det)), k = Math.Max(0.2, Math.Min(3, (aa * br - ab * ar) / det));
        double[] o = new double[3 + groups]; o[0] = n; o[1] = k;
        for (int g = 0; g < groups; g++) o[3 + g] = mr[g] + n * mf[g] + k * mw[g];
        double e = 0; for (int i = 0; i < m; i++) { double x = rssi[i] - (o[3 + group[i]] - n * f[i] - k * wall[i]); e += x * x; }
        o[2] = Math.Sqrt(e / Math.Max(1, m));
        return o;
    }
}
}
