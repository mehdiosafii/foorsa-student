registerProcessor('tap', class extends AudioWorkletProcessor {
  constructor() { super(); this.block = new Float32Array(1600); this.at = 0; }
  process([input]) {
    const x = input[0] || new Float32Array(128);
    for (let i = 0; i < 128; i++) { this.block[this.at++] = x[i]; if (this.at === 1600) { this.port.postMessage(this.block.slice()); this.at = 0; } }
    return true;
  }
});
