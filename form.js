// Seitliche Ansicht: zählt Liegestütze über den Ellbogenwinkel und beurteilt die Haltung.
// push(t, p, W, H): t in ms, p = 33 Körperpunkte (MediaPipe Pose) oder null, W/H = Bildgröße.
// Liefert "ready", "down", "rep", "short" (nicht tief genug) oder null. Nach "rep" steht in .last die Bewertung.
class FormCounter {
  constructor(o = {}) {
    Object.assign(this, { upAt: 140, downAt: 105, shortAt: 128, sag: 0.08, pike: 0.13, still: 500 }, o);
    this.state = "calib"; this.seen = -1e9; this.e = null; this.h = 0; this.since = null;
    this.reset();
  }
  reset() { this.min = 180; this.bad = { sag: 0, pike: 0 }; this.n = 0; }
  get depth() { return this.e == null || this.state === "calib" ? 0 : Math.max(0, Math.min(1, (this.upAt - this.e) / (this.upAt - this.downAt))); }
  // Winkel und Hüftabweichung der besser sichtbaren Körperseite, null wenn keine Liegestützposition
  measure(p, W, H) {
    if (!p) return null;
    const side = [[11, 13, 15, 23, 25, 27], [12, 14, 16, 24, 26, 28]].map(ix => ({ ix, v: Math.min(...[0, 1, 2, 3].map(i => p[ix[i]].visibility ?? 1)) })).sort((a, b) => b.v - a.v)[0];
    if (side.v < 0.4) return null;
    const [s, el, wr, hi, kn, an] = side.ix.map(i => ({ x: p[i].x * W, y: p[i].y * H, v: p[i].visibility ?? 1 }));
    const foot = an.v > 0.4 ? an : kn.v > 0.4 ? kn : null; if (!foot) return null;
    const a = Math.atan2(s.y - el.y, s.x - el.x) - Math.atan2(wr.y - el.y, wr.x - el.x);
    let elbow = Math.abs(a * 180 / Math.PI); if (elbow > 180) elbow = 360 - elbow;
    const dx = foot.x - s.x, dy = foot.y - s.y, len = Math.hypot(dx, dy);
    if (Math.abs(dy) > Math.abs(dx) * 0.8 || wr.y < s.y) return null;          // steht, sitzt oder Hände nicht am Boden
    const along = ((hi.x - s.x) * dx + (hi.y - s.y) * dy) / (len * len), line = s.y + along * dy;
    return { elbow, hip: (hi.y - line) / len, side: side.v };                    // hip > 0: Hüfte hängt unter der Linie
  }
  push(t, p, W, H) {
    const m = this.measure(p, W, H);
    if (!m) { if (t - this.seen > 2000 && this.state !== "calib") { this.state = "calib"; this.e = null; } this.since = null; return null; }
    const gap = t - this.seen; this.seen = t;
    this.e = this.e == null || gap > 400 ? m.elbow : this.e + (m.elbow - this.e) * 0.6;
    this.h = gap > 400 ? m.hip : this.h + (m.hip - this.h) * 0.4;
    if (this.state === "calib") {
      this.since ??= t; if (t - this.since < this.still || this.e < this.upAt) return null;   // erst Haltung, dann gestreckte Arme
      this.state = "up"; this.reset(); return "ready";
    }
    this.min = Math.min(this.min, this.e); this.n++;
    if (this.h > this.sag) this.bad.sag++; else if (this.h < -this.pike) this.bad.pike++;
    if (this.state === "up" && this.e < this.downAt) { this.state = "down"; return "down"; }
    if (this.e > this.upAt) {
      const was = this.state, min = this.min, share = k => this.bad[k] / this.n;
      this.last = share("sag") > 0.35 ? "sag" : share("pike") > 0.35 ? "pike" : "ok";
      if (was === "down") { this.state = "up"; this.reset(); return "rep"; }
      if (min < this.shortAt) { this.reset(); return "short"; }
      if (this.min < 180 && min > this.upAt) this.reset();
    }
    return null;
  }
}
if (typeof module !== "undefined") module.exports = FormCounter;
