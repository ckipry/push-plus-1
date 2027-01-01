// Zählt Liegestütze aus der Gesichtsbreite im Kamerabild.
// Das iPhone liegt unter dem Gesicht: runter = Gesicht wird größer, hoch = kleiner.
// push(t, w): t in ms, w = Gesichtsbreite / kürzere Bildseite, null = kein Gesicht.
// Liefert "ready" (Startposition erkannt), "down", "rep" oder null.
class RepCounter {
  constructor(o = {}) {
    Object.assign(this, { down: 1.6, up: 1.3, still: 1200, minRep: 500, maxLost: 6000 }, o);
    this.base = 0;      // Gesichtsbreite in der oberen Position
    this.state = "calib";
    this.w = 0;         // geglättete Breite
    this.seen = -1e9;   // zuletzt ein Gesicht gesehen
    this.win = [];      // letzte Messwerte, um Stillstand zu erkennen
  }
  // Annäherung für die Anzeige: 0 = oben, 1 = tief genug
  get depth() {
    if (!this.base) return 0;
    if (this.state === "down" && this.lost) return 1;
    return Math.max(0, Math.min(1, (this.w / this.base - 1) / (this.down - 1)));
  }
  steady(t, w, ms) {
    this.win.push([t, w]);
    while (this.win.length && t - this.win[0][0] > ms * 1.15) this.win.shift();
    if (t - this.win[0][0] < ms * 0.85 || this.win.length < 5) return 0;
    const v = this.win.map(x => x[1]), lo = Math.min(...v), hi = Math.max(...v);
    return hi / lo < 1.12 ? v.sort((a, b) => a - b)[v.length >> 1] : 0;
  }
  push(t, w) {
    if (w == null) {
      this.lost = true;
      const gap = t - this.seen;
      if (this.state === "calib") { if (gap > 400) this.win = []; return null; }
      // Ganz nah verliert die Erkennung das Gesicht. War es vorher schon größer, ist das "unten".
      if (this.state === "up" && gap > 120 && gap < 600 && this.w > this.base * 1.3) return this.goDown(t);
      // Lange weg: aufgestanden oder Pause, das zählt nicht.
      if (gap > this.maxLost) { this.state = "up"; this.win = []; this.w = this.base; }
      return null;
    }
    this.w = t - this.seen > 300 ? w : this.w + (w - this.w) * 0.6;
    this.seen = t; this.lost = false;

    if (this.state === "calib") {
      const s = this.steady(t, w, this.still);
      if (!s) return null;
      this.base = s; this.state = "up"; this.low = s; this.win = [];
      return "ready";
    }
    if (this.state === "up") {
      this.low = Math.min(this.low, this.w);
      if (this.low < this.base * 0.9) this.base += (this.low - this.base) * 0.1;
      if (this.w > this.base * this.down) return this.goDown(t);
      return null;
    }
    // unten
    const s = this.steady(t, w, 4000);
    if (s) { this.base = s; this.low = s; this.state = "up"; this.win = []; return null; } // neue Grundposition
    if (this.w < this.base * this.up) {
      this.state = "up"; this.low = this.w; this.win = [];
      if (t - this.downAt < this.minRep / 2 || t - (this.repAt ?? -1e9) < this.minRep) return null;
      this.repAt = t;
      return "rep";
    }
    return null;
  }
  goDown(t) { this.state = "down"; this.downAt = t; this.win = []; return "down"; }
}
if (typeof module !== "undefined") module.exports = RepCounter;
