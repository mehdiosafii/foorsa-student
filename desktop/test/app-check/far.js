// The client's end of a call: each packet is decoded as it arrives, so that what is heard does not hang on how
// this computer plays sound, or whether it can.
onrtctransform = async ({ transformer: { readable, writable, options: { port } } }) => {
  const decoder = new AudioDecoder({
    error: error => port.postMessage({ error: String(error) }),
    output: sound => {
      const x = new Float32Array(sound.numberOfFrames), out = new Float32Array(x.length / 3);
      sound.copyTo(x, { planeIndex: 0, format: 'f32-planar' });
      for (let i = 0; i < out.length; i++) out[i] = (x[3 * i] + x[3 * i + 1] + x[3 * i + 2]) / 3;   // 48 to 16 kHz
      port.postMessage({ at: sound.timestamp, samples: out }, [out.buffer]);
      sound.close();
    }
  });
  decoder.configure({ codec: 'opus', sampleRate: 48000, numberOfChannels: 1 });
  await readable.pipeThrough(new TransformStream({ transform(packet, to) {
    // One without sound comes when the microphone is changed.
    if (packet.data.byteLength) decoder.decode(new EncodedAudioChunk({ type: 'key', timestamp: Math.round((packet.timestamp ?? packet.getMetadata().rtpTimestamp) / 0.048), data: packet.data }));
    to.enqueue(packet);
  } })).pipeTo(writable);
};
