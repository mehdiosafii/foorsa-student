// "Foorsa Voice": takes other people's voices out of what the microphone hears, on this computer only.
// The desktop app (../src/voice.js) starts it when somebody who has voice cleaning on opens the
// microphone, and talks to it over stdin and stdout. It never opens a file but the models and never
// uses the network. If it stops, the app carries on with the plain microphone.
//
//   foorsa-voice <folder with the models> <the ONNX Runtime library>
//
// Every message, both ways, little endian: u32 size of what follows, u8 kind, u32 id, then the payload.
// Sound is 16 kHz mono float32.
//   'I'            -> 'i' JSON about this build               'B' -> 'b' JSON, how fast this computer is
//   'O' u32 hops, 48000 samples (3 s of the voice to keep)    -> 'o' once the stream is open
//   'P' samples    -> 'c' cleaned samples, 24 ms behind       'F' -> what is left, then 'f'
//   'X' closes the stream                                     'V' samples -> 'v' 256 numbers (whose voice)
//   'e' text       <- a request that failed
//
// VoxLock (Arbaz Siddiqui, Apache-2.0) does the isolating; the streaming below is its core.py in C++.
// The voice check is WeSpeaker's ResNet34 (CC BY 4.0, trained on VoxCeleb). See NOTICE.md.
#define ORT_API_MANUAL_INIT
#include "onnxruntime_cxx_api.h"

#include <algorithm>
#include <array>
#include <atomic>
#include <chrono>
#include <cmath>
#include <condition_variable>
#include <cstdint>
#include <cstdio>
#include <cstring>
#include <deque>
#include <map>
#include <memory>
#include <mutex>
#include <string>
#include <thread>
#include <vector>

#ifdef _WIN32
#define WIN32_LEAN_AND_MEAN
#define NOMINMAX
#include <fcntl.h>
#include <io.h>
#include <windows.h>
using Path = std::wstring;
#define P(x) L##x
#else
#include <dlfcn.h>
#include <pthread.h>
#include <unistd.h>
#ifdef __APPLE__
#include <pthread/qos.h>
#endif
using Path = std::string;
#define P(x) x
#endif

namespace {

constexpr int kVersion = 1;
constexpr int kRate = 16000, kHop = 128, kFft = 512, kPad = 256, kSample = 3 * kRate;
constexpr uint32_t kMaxMessage = 64u << 20;
constexpr float kPi = 3.14159265358979323846f;
using Samples = std::vector<float>;
using Clock = std::chrono::steady_clock;

double msSince(Clock::time_point t) { return std::chrono::duration<double, std::milli>(Clock::now() - t).count(); }

// ---- messages -------------------------------------------------------------------------------

std::mutex outMutex;
void send(uint8_t kind, uint32_t id, const void* data, size_t bytes) {
  std::lock_guard<std::mutex> lock(outMutex);
  uint8_t head[9];
  const uint32_t size = static_cast<uint32_t>(bytes + 5);
  std::memcpy(head, &size, 4); head[4] = kind; std::memcpy(head + 5, &id, 4);
  // Nobody reads any more: the app has gone, and so does this.
  if (std::fwrite(head, 1, 9, stdout) != 9 || (bytes && std::fwrite(data, 1, bytes, stdout) != bytes) || std::fflush(stdout) != 0) std::_Exit(0);
}
void send(uint8_t kind, uint32_t id, const std::string& text) { send(kind, id, text.data(), text.size()); }
void send(uint8_t kind, uint32_t id, const Samples& s) { send(kind, id, s.data(), s.size() * 4); }

// A call's sound is due every few milliseconds: ahead of ordinary work, on the fast cores. A voice check may wait for it.
void priority(bool sound) {
#ifdef _WIN32
  SetThreadPriority(GetCurrentThread(), sound ? THREAD_PRIORITY_ABOVE_NORMAL : THREAD_PRIORITY_NORMAL);
#elif defined(__APPLE__)
  pthread_set_qos_class_self_np(sound ? QOS_CLASS_USER_INTERACTIVE : QOS_CLASS_USER_INITIATED, 0);
#else
  if (!sound && nice(5) == -1) return;                    // Linux, where only the tests run: this thread alone
#endif
}

// ---- models ---------------------------------------------------------------------------------

struct Models {
  Ort::Env env{nullptr};
  Ort::Session enroll{nullptr}, chunk{nullptr}, speaker{nullptr};
  Ort::MemoryInfo cpu{nullptr};
  std::mutex speakerMutex;

  explicit Models(const Path& folder) {
    env = Ort::Env(ORT_LOGGING_LEVEL_FATAL, "foorsa-voice");
    cpu = Ort::MemoryInfo::CreateCpu(OrtArenaAllocator, OrtMemTypeDefault);
    Ort::SessionOptions options;
    options.SetIntraOpNumThreads(1);
    options.SetInterOpNumThreads(1);
    options.SetGraphOptimizationLevel(GraphOptimizationLevel::ORT_ENABLE_ALL);
    options.AddConfigEntry("session.set_denormal_as_zero", "1");   // near silence is as fast as speech
    enroll = Ort::Session(env, (folder + P("/enroll.onnx")).c_str(), options);
    chunk = Ort::Session(env, (folder + P("/chunk_int8.onnx")).c_str(), options);
    speaker = Ort::Session(env, (folder + P("/speaker.onnx")).c_str(), options);
  }
  Ort::Value tensor(const Samples& data, std::vector<int64_t> shape) const {
    return Ort::Value::CreateTensor<float>(cpu, const_cast<float*>(data.data()), data.size(), shape.data(), shape.size());
  }
};

Samples take(const Ort::Value& value) {
  const auto count = value.GetTensorTypeAndShapeInfo().GetElementCount();
  const float* data = value.GetTensorData<float>();
  return Samples(data, data + count);
}

// The voice a stream keeps, as VoxLock's network wants it.
struct Voice {
  Samples n, k, v;
  Voice(Models& m, const Samples& sample) {
    if (sample.size() != static_cast<size_t>(kSample)) throw std::runtime_error("the voice sample is not 3 s long");
    const char* in[] = {"enroll"};
    const char* out[] = {"enroll_n", "k", "v"};
    Ort::Value input = m.tensor(sample, {1, kSample});
    auto r = m.enroll.Run(Ort::RunOptions{nullptr}, in, &input, 1, out, 3);
    n = take(r[0]); k = take(r[1]); v = take(r[2]);
  }
};

// ---- the isolating stream (VoxLock's core.py, class Stream) ---------------------------------

class Stream {
 public:
  Stream(Models& models, const Samples& sample) : m(models), voice(models, sample), h(6 * 32 * 256, 0.f), c(h) {
    for (int i = 0; i < kFft; ++i) { const float w = .5f - .5f * std::cos(2 * kPi * i / kFft); win2[i] = w * w; }
    begin();
  }
  // Any number of samples in; what is ready comes out, 24 ms behind.
  Samples push(const float* x, size_t n, int hops) {
    taken += n;
    if (!running) {
      head.insert(head.end(), x, x + n);
      if (head.size() <= static_cast<size_t>(kPad)) return {};
      buf.reserve(kPad + head.size());
      for (int i = kPad; i >= 1; --i) buf.push_back(head[i]);
      buf.insert(buf.end(), head.begin(), head.end());
      dropped = kPad; running = true;
    } else {
      buf.insert(buf.end(), x, x + n);
    }
    Samples y = run(hops);
    given += y.size();
    return y;
  }
  Samples finish() {
    Samples y;
    if (running) {
      const size_t end = buf.size();
      for (int i = 2; i <= kPad + 1; ++i) buf.push_back(buf[end - i]);
      const size_t frames = 1 + (buf.size() - kFft) / kHop;
      buf.resize(std::max(buf.size(), (frames - 1) * kHop + kFft), 0.f);
      y = run(50);
      for (int i = 0; i < kFft; ++i) y.push_back(ola[i] / (env[i] > 1e-11f ? env[i] : 1.f) * -.5f);
      y.resize(std::min(y.size(), taken > given ? taken - given : 0));
    }
    begin();
    return y;
  }

 private:
  void begin() {
    head.clear(); buf.clear(); ola.assign(kFft, 0.f); env.assign(kFft, 0.f);
    dropped = 0; taken = given = 0; running = false;
  }
  Samples run(int hops) {
    static const char* in[] = {"wav", "enroll_n", "k", "v", "h", "c"};
    static const char* names[] = {"frames", "h_out", "c_out"};
    Samples out;
    size_t at = 0;
    while (buf.size() - at >= static_cast<size_t>(kFft)) {
      const int k = std::min<int>(hops, 1 + static_cast<int>((buf.size() - at - kFft) / kHop));
      const size_t need = static_cast<size_t>(k - 1) * kHop + kFft;
      std::array<int64_t, 2> shape{1, static_cast<int64_t>(need)};
      Ort::Value inputs[] = {
        Ort::Value::CreateTensor<float>(m.cpu, buf.data() + at, need, shape.data(), 2),
        m.tensor(voice.n, {257, 376}), m.tensor(voice.k, {32, 2, 64, 298}), m.tensor(voice.v, {32, 2, 298, 64}),
        m.tensor(h, {6, 32, 256}), m.tensor(c, {6, 32, 256})};
      auto r = m.chunk.Run(Ort::RunOptions{nullptr}, in, inputs, 6, names, 3);
      const float* frames = r[0].GetTensorData<float>();
      ola.resize(kFft + k * kHop, 0.f); env.resize(kFft + k * kHop, 0.f);
      for (int j = 0; j < k; ++j)
        for (int i = 0; i < kFft; ++i) { ola[j * kHop + i] += frames[j * kFft + i]; env[j * kHop + i] += win2[i]; }
      h = take(r[1]); c = take(r[2]);
      const size_t done = static_cast<size_t>(k) * kHop;
      for (size_t i = 0; i < done; ++i) {
        if (dropped) { --dropped; continue; }
        out.push_back(ola[i] / (env[i] > 1e-11f ? env[i] : 1.f) * -.5f);   // the network answers at about -2x
      }
      ola.erase(ola.begin(), ola.begin() + done); env.erase(env.begin(), env.begin() + done);
      at += done;
    }
    buf.erase(buf.begin(), buf.begin() + at);
    return out;
  }

  Models& m;
  Voice voice;
  Samples h, c, head, buf, ola, env;
  std::array<float, kFft> win2{};
  size_t dropped = 0, taken = 0, given = 0;
  bool running = false;
};

// ---- whose voice is it (WeSpeaker ResNet34 on Kaldi's 80-band log mel) ----------------------

class Fbank {
 public:
  static constexpr int kBands = 80, kWindow = 400, kStep = 160;
  Fbank() {
    for (int i = 0; i < kWindow; ++i) window[i] = .54f - .46f * std::cos(2 * kPi * i / (kWindow - 1));
    for (int i = 0; i < kFft / 2; ++i) { turn[2 * i] = std::cos(-2 * kPi * i / kFft); turn[2 * i + 1] = std::sin(-2 * kPi * i / kFft); }
    const auto mel = [](double f) { return 1127.0 * std::log(1.0 + f / 700.0); };
    const double lo = mel(20), hi = mel(kRate / 2.0), step = (hi - lo) / (kBands + 1);
    for (int b = 0; b < kBands; ++b) {
      const double left = lo + b * step, centre = left + step, right = centre + step;
      for (int i = 0; i < kFft / 2; ++i) {
        const double at = mel(static_cast<double>(kRate) * i / kFft);
        if (at <= left || at >= right) continue;
        bands[b].push_back({i, static_cast<float>(at <= centre ? (at - left) / (centre - left) : (right - at) / (right - centre))});
      }
    }
  }
  // Frames of 80 values, each band's mean over the piece taken off.
  Samples operator()(const Samples& x, int64_t& frames) const {
    frames = x.size() < kWindow ? 0 : 1 + (static_cast<int64_t>(x.size()) - kWindow) / kStep;
    Samples out(frames * kBands);
    std::array<float, 2 * kFft> z;
    for (int64_t t = 0; t < frames; ++t) {
      std::array<float, kWindow> f;
      double mean = 0;
      for (int i = 0; i < kWindow; ++i) { f[i] = x[t * kStep + i] * 32768.f; mean += f[i]; }
      for (auto& v : f) v -= static_cast<float>(mean / kWindow);
      for (int i = kWindow - 1; i > 0; --i) f[i] -= .97f * f[i - 1];
      f[0] -= .97f * f[0];
      z.fill(0.f);
      for (int i = 0; i < kWindow; ++i) z[2 * reversed(i)] = f[i] * window[i];
      transform(z);
      for (int b = 0; b < kBands; ++b) {
        float e = 0;
        for (const auto& [i, w] : bands[b]) e += w * (z[2 * i] * z[2 * i] + z[2 * i + 1] * z[2 * i + 1]);
        out[t * kBands + b] = std::log(std::max(e, 1.1920928955078125e-07f));
      }
    }
    for (int b = 0; b < kBands && frames; ++b) {
      double mean = 0;
      for (int64_t t = 0; t < frames; ++t) mean += out[t * kBands + b];
      for (int64_t t = 0; t < frames; ++t) out[t * kBands + b] -= static_cast<float>(mean / frames);
    }
    return out;
  }

 private:
  static int reversed(int i) { int r = 0; for (int b = 0; b < 9; ++b) r |= ((i >> b) & 1) << (8 - b); return r; }
  void transform(std::array<float, 2 * kFft>& z) const {
    for (int size = 2; size <= kFft; size *= 2) {
      const int half = size / 2, stride = kFft / size;
      for (int s = 0; s < kFft; s += size)
        for (int i = 0; i < half; ++i) {
          const float wr = turn[2 * i * stride], wi = turn[2 * i * stride + 1];
          float *a = &z[2 * (s + i)], *b = &z[2 * (s + i + half)];
          const float br = b[0] * wr - b[1] * wi, bi = b[0] * wi + b[1] * wr;
          b[0] = a[0] - br; b[1] = a[1] - bi; a[0] += br; a[1] += bi;
        }
    }
  }
  std::array<float, kWindow> window{};
  std::array<float, kFft> turn{};
  std::array<std::vector<std::pair<int, float>>, kBands> bands;
};

Samples whose(Models& m, const Fbank& fbank, const Samples& x) {
  int64_t frames = 0;
  const Samples f = fbank(x, frames);
  if (frames < 10) throw std::runtime_error("too short to tell whose voice it is");
  const char* in[] = {"feats"};
  std::lock_guard<std::mutex> lock(m.speakerMutex);
  Ort::AllocatorWithDefaultOptions allocator;
  const auto name = m.speaker.GetOutputNameAllocated(0, allocator);
  const char* out[] = {name.get()};
  Ort::Value input = m.tensor(f, {1, frames, Fbank::kBands});
  auto r = m.speaker.Run(Ort::RunOptions{nullptr}, in, &input, 1, out, 1);
  Samples e = take(r[0]);
  double norm = 0;
  for (float v : e) norm += v * v;
  for (float& v : e) v = static_cast<float>(v / std::sqrt(norm + 1e-12));
  return e;
}

// ---- one worker a stream, one for the voice checks ------------------------------------------

struct Job { uint8_t kind; uint32_t id; Samples data; int hops; };

class Worker {
 public:
  Worker(Models& models, const Fbank& bank, bool sound) : m(models), fbank(bank), thread([this, sound] { priority(sound); work(); }) {}
  ~Worker() {
    { std::lock_guard<std::mutex> lock(mutex); closed = true; }
    ready.notify_one();
    thread.join();
  }
  void add(Job job) {
    { std::lock_guard<std::mutex> lock(mutex); jobs.push_back(std::move(job)); }
    ready.notify_one();
  }

 private:
  void work() {
    std::unique_ptr<Stream> stream;
    int hops = 8;
    Samples waiting;
    for (;;) {
      Job job;
      {
        std::unique_lock<std::mutex> lock(mutex);
        ready.wait(lock, [this] { return closed || !jobs.empty(); });
        if (closed) return;
        job = std::move(jobs.front()); jobs.pop_front();
      }
      try {
        if (job.kind == 'V') send('v', job.id, whose(m, fbank, job.data));
        else if (job.kind == 'O') {
          hops = std::clamp(job.hops, 1, 50); waiting.clear();
          stream = std::make_unique<Stream>(m, job.data);
          send('o', job.id, nullptr, 0);
        } else if (!stream) throw std::runtime_error("no voice yet");
        else if (job.kind == 'P') {
          // A whole block at a time: smaller ones cost more than they are worth.
          waiting.insert(waiting.end(), job.data.begin(), job.data.end());
          const size_t block = static_cast<size_t>(hops) * kHop, whole = waiting.size() / block * block;
          for (size_t at = 0; at < whole;) {
            // Behind by several blocks (a long note, the start of a call): larger bites, still answered as they come.
            const size_t bite = whole - at >= 25 * kHop ? std::max<size_t>(block, 25 * kHop) : block;
            const size_t n = std::min(bite, whole - at);
            send('c', job.id, stream->push(waiting.data() + at, n, std::max<int>(hops, static_cast<int>(n / kHop))));
            at += n;
            std::lock_guard<std::mutex> lock(mutex);
            if (closed) return;
          }
          waiting.erase(waiting.begin(), waiting.begin() + whole);
        } else if (job.kind == 'F') {
          Samples y = waiting.empty() ? Samples{} : stream->push(waiting.data(), waiting.size(), 25);
          const Samples rest = stream->finish();
          waiting.clear();
          y.insert(y.end(), rest.begin(), rest.end());
          send('c', job.id, y);
          send('f', job.id, nullptr, 0);
        }
      } catch (const std::exception& error) { send('e', job.id, std::string(error.what())); }
    }
  }

  Models& m;
  const Fbank& fbank;
  std::mutex mutex;
  std::condition_variable ready;
  std::deque<Job> jobs;
  bool closed = false;
  std::thread thread;
};

// How long this computer takes for one second of sound, by block, and for one voice check.
std::string speed(Models& m, const Fbank& fbank) {
  Samples x(kRate * 4);
  uint32_t seed = 7;
  for (size_t i = 0; i < x.size(); ++i) {   // something voice-like: a buzz under a moving hiss
    seed = seed * 1664525u + 1013904223u;
    const float noise = static_cast<float>(seed >> 8) / 8388608.f - 1.f, t = static_cast<float>(i) / kRate;
    x[i] = .08f * (.5f + .5f * std::sin(2 * kPi * 3 * t)) * (std::sin(2 * kPi * 140 * t) + .4f * std::sin(2 * kPi * 700 * t) + .3f * noise);
  }
  auto t0 = Clock::now();
  Stream stream(m, Samples(x.begin(), x.begin() + kSample));
  const double enrolled = msSince(t0);
  std::string text = "{\"enroll\":" + std::to_string(enrolled);
  stream.push(x.data(), 8 * kHop + kFft, 8);
  size_t at = 8 * kHop + kFft;
  for (int hops : {5, 8, 12, 16}) {
    std::vector<double> times;
    const size_t block = static_cast<size_t>(hops) * kHop;
    for (int i = 0; i < 9 && at + block <= x.size(); ++i, at += block) {
      t0 = Clock::now(); stream.push(x.data() + at, block, hops); times.push_back(msSince(t0) / (hops * 8.0));
    }
    std::sort(times.begin(), times.end());
    text += ",\"b" + std::to_string(hops * 8) + "\":" + std::to_string(times[times.size() / 2]);
  }
  t0 = Clock::now(); whose(m, fbank, Samples(x.begin(), x.begin() + kRate));
  return text + ",\"check\":" + std::to_string(msSince(t0)) + "}";
}

bool readAll(void* to, size_t bytes) { return std::fread(to, 1, bytes, stdin) == bytes; }

int serve(Models& models, const char* runtime) {
  const Fbank fbank;
  std::map<uint32_t, std::unique_ptr<Worker>> streams;
  Worker checks(models, fbank, false);
  std::vector<uint8_t> body;
  for (;;) {
    uint8_t head[9];
    if (!readAll(head, 9)) break;
    uint32_t size, id;
    std::memcpy(&size, head, 4); std::memcpy(&id, head + 5, 4);
    if (size < 5 || size > kMaxMessage) return 3;
    body.resize(size - 5);
    if (!body.empty() && !readAll(body.data(), body.size())) break;
    const uint8_t kind = head[4];
    Job job{kind, id, {}, 0};
    size_t skip = 0;
    if (kind == 'O') {
      if (body.size() < 4) { send('e', id, std::string("bad request")); continue; }
      uint32_t hops; std::memcpy(&hops, body.data(), 4); job.hops = static_cast<int>(std::min<uint32_t>(hops, 50)); skip = 4;
    }
    job.data.resize((body.size() - skip) / 4);
    if (!job.data.empty()) std::memcpy(job.data.data(), body.data() + skip, job.data.size() * 4);
    for (float& v : job.data) if (!std::isfinite(v)) v = 0.f;   // one bad sample would stay in the network's memory
    if (kind == 'I') send('i', id, "{\"version\":" + std::to_string(kVersion) + ",\"runtime\":\"" + runtime + "\",\"cores\":" + std::to_string(std::thread::hardware_concurrency()) + "}");
    else if (kind == 'B') {
      try { send('b', id, speed(models, fbank)); } catch (const std::exception& error) { send('e', id, std::string(error.what())); }
    } else if (kind == 'V') checks.add(std::move(job));
    else if (kind == 'X') streams.erase(id);
    else if (kind == 'O' || kind == 'P' || kind == 'F') {
      auto& worker = streams[id];
      if (!worker) {
        if (kind != 'O') { streams.erase(id); send('e', id, std::string("no such stream")); continue; }
        if (streams.size() > 4) { streams.erase(id); send('e', id, std::string("too many streams")); continue; }
        worker = std::make_unique<Worker>(models, fbank, true);
      }
      worker->add(std::move(job));
    } else send('e', id, std::string("unknown request"));
  }
  return 0;
}

const OrtApiBase* runtimeAt(const Path& file) {
  using Get = const OrtApiBase* (ORT_API_CALL*)();
#ifdef _WIN32
  const HMODULE lib = LoadLibraryExW(file.c_str(), nullptr, LOAD_WITH_ALTERED_SEARCH_PATH);
  if (!lib) throw std::runtime_error("the runtime did not load (" + std::to_string(GetLastError()) + ")");
  const auto get = reinterpret_cast<Get>(reinterpret_cast<void*>(GetProcAddress(lib, "OrtGetApiBase")));
#else
  void* lib = dlopen(file.c_str(), RTLD_NOW | RTLD_LOCAL);
  if (!lib) throw std::runtime_error(std::string("the runtime did not load: ") + dlerror());
  const auto get = reinterpret_cast<Get>(dlsym(lib, "OrtGetApiBase"));
#endif
  if (!get) throw std::runtime_error("not the runtime");
  return get();
}

int start(int argc, const Path& models, const Path& runtime) {
  if (argc != 3) { std::fputs("usage: foorsa-voice <models> <onnxruntime library>\n", stderr); return 2; }
#ifdef _WIN32
  _setmode(_fileno(stdin), _O_BINARY); _setmode(_fileno(stdout), _O_BINARY);
#endif
  std::setvbuf(stdout, nullptr, _IOFBF, 1 << 16);
  try {
    const OrtApiBase* base = runtimeAt(runtime);
    const OrtApi* api = base->GetApi(ORT_API_VERSION);
    if (!api) throw std::runtime_error(std::string("the runtime is too old: ") + base->GetVersionString());
    Ort::InitApi(api);
    // Never freed: threads may still be inside the runtime when the app goes, and the system takes it all back.
    auto* loaded = new Models(models);
    const int code = serve(*loaded, base->GetVersionString());
    std::fflush(stdout);
    std::_Exit(code);
  } catch (const std::exception& error) {
    send('e', 0, std::string(error.what()));
    std::fprintf(stderr, "%s\n", error.what());
    return 1;
  }
}

}  // namespace

#ifdef _WIN32
int wmain(int argc, wchar_t** argv) { return start(argc, argc > 1 ? argv[1] : L"", argc > 2 ? argv[2] : L""); }
#else
int main(int argc, char** argv) { return start(argc, argc > 1 ? argv[1] : "", argc > 2 ? argv[2] : ""); }
#endif
