# Local RTSP test server

A stdlib-only Python RTSP server plus a VideoToolbox clip generator, for testing `RTSPSource`
without a real camera. Nothing here ships in the app.

```
cd tools/rtsp_test_server
mkdir -p work
swift make_stream.swift h264 1280 720 25 10 work/main.264
swift make_stream.swift h264  640 360 25 10 work/sub.264
swift make_stream.swift hevc 1280 720 25 10 work/main.265
swift make_stream.swift h264 1280 720 25 10 work/people.264 ../../Tests/Fixtures/images/people_pigeons.jpg  # panning photo with people + pigeons (detection)
swift make_stream.swift h264 1920 1080 25 68 work/clip_main.264 ../../samples/people/<clip>.m4v   # a real recording (looped), no label
swift make_stream.swift h264  640  360 25 68 work/clip_sub.264  ../../samples/people/<clip>.m4v
python3 server.py --sub work/sub.264 --url-key TESTKEY123               # :8554, H.264 main + sub
python3 server.py --port 8564 --control-port 8565 --main work/main.265 --no-sprop --url-key TESTKEY123   # H.265, in-band SPS only
```

- `work/` is git-ignored: clips made from `samples/` contain the owner's footage and must never be committed.
- URLs (SecuritySpy-style, the only kind the app accepts): `rtsp://127.0.0.1:8554/stream?cameraNum=0&auth=<key>` (main) and `cameraNum=1` (the `--sub` clip). Any other path or camera number is 404.
- Key: the URL must carry `auth=<key>`, the throwaway **test** key `TESTKEY123` by default (`--url-key` to change it); no key or a wrong one gets 401.
- Simulate failures through the control port: `echo "stall 8" | nc 127.0.0.1 8555` (socket open,
  no data, like a pulled cable), `echo "down 6" | nc …` (camera off), `echo drop | nc …` (reboot).
- `Tests/RTSPIntegrationTests.swift` runs automatically when the server is up (it's skipped in CI).
- `work/` is git-ignored.
