# App iOS điểm danh khuôn mặt offline: Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** App iPhone điểm danh được cả khi mất mạng; server kiểm tra lại mọi lượt offline.

**Architecture:** Server FastAPI thêm xác thực token, vector thứ hai (MobileFaceNet) và API nhận lô. Toàn bộ logic iOS nằm trong Swift Package `ios/FaceCore` (chạy được cả trên macOS, test bằng `swift test`); app target `ios/App` chỉ chứa SwiftUI, camera, Keychain và tác vụ nền.

**Tech Stack:** Python 3.12, FastAPI, SQLite, bcrypt, pytest; Swift 6.3 (language mode 5), SwiftUI, AVFoundation, ONNX Runtime SPM (`microsoft/onnxruntime-swift-package-manager`), CryptoKit, SQLite3, XcodeGen.

**Spec:** `.scaffold/ios-offline-attendance/spec.md`

## Môi trường (thay mục 3 và rủi ro "không build được" của spec)

- Máy phát triển là macOS 27.2 (Apple Silicon) có Xcode 27.3 tại `/Applications/Xcode.app`. Build và test được ngay, không cần máy Mac khác.
- `xcode-select` đang trỏ vào Command Line Tools. Mọi lệnh Swift/Xcode trong plan chạy sau `export DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer` (không cần `sudo`).
- Chưa có simulator runtime và XcodeGen: `xcodebuild -downloadPlatform iOS` (vài GB), `brew install xcodegen`.
- Simulator không có camera. Camera, Keychain, CoreML và chạy nền phải kiểm trên iPhone thật (cần chọn Team ký trong Xcode).

## Global Constraints

- iOS deployment target 16.0; package khai báo thêm `.macOS(.v14)`.
- Ngưỡng server: `MATCH_THRESHOLD=0.40`, `LIVENESS_THRESHOLD=0.50`, `COOLDOWN_SEC=300`, `MIN_FACE_SIZE=80`, `MIN_DET_SCORE=0.60`.
- `MBF_MATCH_THRESHOLD` mặc định `0.40`, là giá trị tạm cho đến khi hiệu chỉnh (Task 10).
- Điện thoại chỉ giữ mẫu của chính người đăng nhập.
- Không lượt offline nào bị xoá khỏi máy khi server chưa trả trạng thái cho đúng `client_id` đó.
- Token hạn 30 ngày, ký bằng `TOKEN_SECRET`.
- Keychain dùng `kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly`.
- Giữ nguyên hành vi `/api/enroll`, `/api/attendance`, `/api/pose` cho web.
- Không commit `*.onnx`, `*.db`, ảnh khuôn mặt.
- Repo chưa có test suite; plan này thêm `pytest` cho server và XCTest cho `FaceCore` (spec 5.10 yêu cầu). Duyệt plan là duyệt việc thêm này.

## Quyết định của plan (spec chưa nói rõ)

- Trùng trong 300 giây ở lô offline trả `already` và vẫn ghi một dòng log với status đó.
- `suspicious_time`: `captured_at > server_now + 120`, hoặc cùng `boot_id` mà `|(sent_at - captured_at) - (mono_sent - mono_captured)| > 120`. Khác `boot_id` thì không kiểm được, không đánh dấu.
- Người đã đăng ký trước đây không có vector `mbf` (ảnh gốc không được lưu), phải đăng ký lại mới điểm danh offline được.
- Hàng đợi dùng SQLite (test được trên macOS).
- Cổng "mờ": phương sai Laplacian trên vùng mặt 112×112 ≥ `40` (giá trị tạm).

## Review Focus

1. DB đang có dữ liệu từ bản cũ: khởi động server mới không mất người dùng/log, web vẫn chạy (Task 1).
2. App bị tắt giữa lúc gửi lô: gửi lại không tạo log đôi, không mất lượt (Task 4, 7).
3. Token hết hạn hoặc người dùng bị xoá khi còn lượt chờ: hàng đợi giữ nguyên, app yêu cầu đăng nhập lại (Task 7).
4. Đăng xuất rồi người khác đăng nhập trên cùng máy: lượt của người trước không bị gửi dưới tên người sau (Task 6).
5. Lượt offline gửi muộn, sai thứ tự thời gian: không làm sai chống trùng của điểm danh online (Task 4).

---

## Cấu trúc file

```
server/app.py              route hiện có + include router mới
server/db.py               (mới) schema, migration, gallery
server/auth.py             (mới) bcrypt, token, dependency current_user
server/mobile_api.py       (mới) /api/auth/*, /api/me/*
server/tests/              conftest.py (FakeEngine), test_*.py
server/export_fixtures.py  (mới) kết quả tham chiếu cho test độ khớp
server/calibrate.py        (mới) FAR/FRR cho ngưỡng mbf
ios/FaceCore/Sources/FaceCore/{Vision,API,Store,Attendance,Enrollment}/
ios/FaceCore/Tests/FaceCoreTests/
ios/App/project.yml, ios/App/Sources/
```

---

### Task 1: Tách DB, migration, lọc theo model và status

**Files:** Create `server/db.py`, `server/tests/conftest.py`, `server/tests/test_migration.py`, `requirements-dev.txt` (`pytest`, `httpx`). Modify `server/app.py`.

**Interfaces — Produces:** `db.connect(path: str) -> sqlite3.Connection` (tạo schema + migrate, chạy lại được); `db.load_gallery(conn, model: str = "arcface_r50") -> tuple[np.ndarray, np.ndarray]`. Fixture `client` (TestClient, `DB_PATH` tạm, `FakeEngine` thay `FaceEngine`, không cần file model). `FakeEngine` đọc "kết quả" từ màu pixel ảnh test: mỗi màu ứng với một `(person, liveness, face_size)`.

Cột mới: `users.password_hash TEXT`; `embeddings.model TEXT NOT NULL DEFAULT 'arcface_r50'`; `logs.source TEXT NOT NULL DEFAULT 'online'`, `status TEXT NOT NULL DEFAULT 'accepted'`, `client_id TEXT`, `captured_at REAL`, `reason TEXT`, `recheck_similarity REAL`, `recheck_liveness REAL`, `suspicious_time INTEGER NOT NULL DEFAULT 0`; unique index trên `logs(client_id)`.

- [ ] Viết test: `test_migrates_old_db_keeping_rows` (tạo DB theo schema cũ có 1 user, 1 embedding, 1 log → `connect` hai lần → `count == 1` mỗi bảng, `model == 'arcface_r50'`, `status == 'accepted'`); `test_gallery_ignores_mbf` (`len(load_gallery(c)[0]) == 1` khi có 1 vector mỗi loại); `test_rejected_log_does_not_trigger_cooldown` (chèn log `rejected` vừa xong → `/api/attendance` trả `status == "ok"`).
- [ ] Chạy `uv pip install -r requirements-dev.txt && .venv/bin/python -m pytest server/tests -q`. Expected: FAIL (`No module named 'db'`).
- [ ] Implement. Chống trùng trong `/api/attendance` đổi thành `WHERE user_id=? AND status='accepted' ORDER BY ts DESC`. `/api/logs` mặc định chỉ trả `accepted`.
- [ ] Chạy lại pytest: PASS. Commit `refactor(server): split db module and migrate schema for mobile`.

### Task 2: Đăng nhập bằng token

**Files:** Create `server/auth.py`, `server/mobile_api.py`, `server/tests/test_auth.py`. Modify `server/app.py`, `requirements.txt` (`bcrypt`).

**Interfaces — Produces:** `auth.hash_password(str) -> str`; `auth.make_token(user_id: int, now: float) -> str` (HMAC-SHA256, stdlib); `auth.current_user(...) -> int` (FastAPI dependency, header `Authorization: Bearer`). `POST /api/auth/signup` form `code,name,password` và `POST /api/auth/login` form `code,password` → `{"token", "user": {"id","code","name","has_template"}}`.

- [ ] Viết test: signup rồi login trả 200; signup trùng `code` → 409 và mật khẩu cũ không đổi; sai mật khẩu → 401; token quá 30 ngày → 401; token của user đã xoá → 401; không đặt `TOKEN_SECRET` → 503 ở `/api/auth/*`, web `/api/attendance` vẫn 200; người đăng ký qua `/api/enroll` và người có sẵn trong DB login được với `password == code`.
- [ ] Chạy pytest: FAIL.
- [ ] Implement. Mật khẩu mặc định bằng `code` được đặt trong `/api/enroll` và lúc khởi động cho user có `password_hash IS NULL`. Ghi chú trong README: phải đổi trước khi dùng thật.
- [ ] PASS. Commit `feat(server): token auth`.

### Task 3: Vector MobileFaceNet, đăng ký và tải mẫu

**Files:** Modify `server/engine.py`, `server/app.py`, `server/mobile_api.py`, `download_models.sh`. Create `server/tests/test_template.py`.

**Interfaces — Produces:** `FaceEngine.embed_mobile(img) -> np.ndarray | None` (detect bằng `det_500m.onnx`, embed bằng `w600k_mbf.onnx`, giống đường đi trên máy). Hàm chung `enroll_frames(code, name, frames) -> dict` dùng cho cả `/api/enroll` và `POST /api/me/enroll` (field `files`). `GET /api/me/template` →
`{"version": int, "model": "w600k_mbf", "dim": 512, "vectors": [base64 float32 LE], "match_threshold", "liveness_threshold", "cooldown_sec", "min_face_size", "min_det_score"}`; `version` = id embedding `mbf` lớn nhất của user; chưa có vector `mbf` → 404 `{"detail": "no_template"}`.

`download_models.sh` thêm: tải `https://github.com/deepinsight/insightface/releases/download/v0.7/buffalo_sc.zip`, giải nén `det_500m.onnx`, `w600k_mbf.onnx` (đã kiểm: detector 9 output giống `det_10g`, embedder input `N×3×112×112`, output 512).

- [ ] Kiểm giấy phép model InsightFace tại README upstream, ghi vào `README.md`. Theo hiểu biết hiện tại, model pretrained chỉ cho nghiên cứu phi thương mại; nếu đúng thì không được dùng thật.
- [ ] Viết test: `/api/me/enroll` 3 ảnh hợp lệ → template có 3 vector, `len(b64decode(v)) == 2048`; web `/api/enroll` cũng tạo vector `mbf`; 2 ảnh → `ok == False`; mặt của người khác → bị từ chối; không token → 401; user chỉ có vector cũ → 404.
- [ ] Chạy FAIL, implement, chạy PASS.
- [ ] Chạy `./download_models.sh`, khởi động server, đăng ký bằng web một người. Expected: log server không lỗi, `sqlite3 server/attendance.db "select model,count(*) from embeddings group by model"` có cả hai.
- [ ] Commit `feat(server): mobile face template`.

### Task 4: Điểm danh 1:1 online và nhận lô offline

**Files:** Modify `server/mobile_api.py`, `server/app.py`, `client/index.html` (bảng nhật ký). Create `server/tests/test_attendance_batch.py`.

**Interfaces — Produces:**
- `POST /api/me/attendance` form `file` → cùng dạng JSON với `/api/attendance`; `status`: `ok|already|mismatch|spoof|no_face|too_small`.
- `POST /api/me/attendance/batch` multipart: `items` (JSON) = `{"sent_at", "mono_sent", "boot_id", "items": [{"client_id","captured_at","mono_captured","boot_id","similarity","liveness","model_version"}]}`, `frames` (tên file = `client_id`), tối đa 20. Trả `{"results": [{"client_id","status","reason","suspicious_time"}]}`; `status`: `accepted|rejected|already|duplicate`; `reason`: `no_face|spoof|mismatch|too_small|bad_image|null`. Thời gian là Unix giây.
- `GET /api/logs?all=1` trả thêm `status, source, reason, suspicious_time`.

- [ ] Viết test: ảnh đúng người → `accepted`, `logs.source == 'offline'`, `ts` theo `captured_at`; gửi lại cùng lô → `duplicate`, số log không đổi; ảnh người khác → `rejected/mismatch`; liveness thấp → `rejected/spoof`; file không giải mã được → `rejected/bad_image` và các item khác vẫn xử lý; item thiếu frame → không có trong `results`; hai lượt cách nhau 299 s → `already`, 301 s → `accepted`, gửi theo thứ tự ngược vẫn đúng; lượt online sau một lượt offline cũ 1 giờ → `ok`; `captured_at = now + 121` → `suspicious_time`; cùng `boot_id` lệch 121 s → `suspicious_time`; khác `boot_id` → không đánh dấu; 21 item → 413; web `/api/logs` không trả dòng `rejected`.
- [ ] Chạy FAIL, implement, chạy PASS. Chống trùng: log `accepted` của user có `|ts - captured_at| < COOLDOWN_SEC`. Kiểm `client_id` và chèn trong cùng `db_lock`. `client_id` đã thuộc user khác → `rejected`.
- [ ] Web: bảng nhật ký hiện nhãn "giờ đáng ngờ" khi `suspicious_time`. Mở web xác nhận.
- [ ] Commit `feat(server): 1:1 attendance and offline batch re-check`.

### Task 5: `FaceCore` Vision và test độ khớp

**Files:** Create `ios/FaceCore/Package.swift`, `Sources/FaceCore/Vision/{BGRImage,SCRFD,Aligner,Embedder,Liveness,FacePipeline}.swift`, `Tests/FaceCoreTests/ParityTests.swift`, `server/export_fixtures.py`. Modify `.gitignore` (`ios/fixtures/`, `.build/`, `*.xcodeproj`).

**Interfaces — Produces:**
- `struct BGRImage { width; height; pixels: [UInt8]; init(cgImage:); init(contentsOf: URL) throws }` (áp orientation EXIF)
- `struct Face { bbox: CGRect; score: Float; kps: [CGPoint] }`
- `final class FacePipeline { init(modelDir: URL, useCoreML: Bool) throws; func analyze(_ img: BGRImage) throws -> FaceAnalysis }`, `struct FaceAnalysis { faces: Int; face: Face?; sharpness: Float }`, `func liveness(_:face:) throws -> Float`, `func embed(_:face:) throws -> [Float]` (chuẩn hoá L2)

Phải bám `server/engine.py`: letterbox 640 góc trên trái, `(x-127.5)/128` RGB cho detector; score 0.5, NMS 0.4; embedder `(x-127.5)/127.5` RGB; liveness nhận BGR 0..255, crop 80×80 hệ số 2.7 và 4.0, lấy xác suất lớp 1 trung bình. Resize và warp nội suy bilinear theo quy ước toạ độ của OpenCV (`src = (dst+0.5)*scale-0.5` khi resize), viền 0. Căn chỉnh dùng similarity transform bình phương tối thiểu (Umeyama) thay cho LMEDS. CoreML không tạo được session thì tạo lại bằng CPU.

Ảnh fixture: người làm đặt ít nhất 5 ảnh PNG mặt thật vào `ios/fixtures/faces/` (không commit). `export_fixtures.py` ghi `ios/fixtures/expected.json`: `{file, bbox, kps, embedding, liveness}` chạy bằng CPU.

- [ ] Viết `ParityTests`: với mỗi ảnh, `XCTAssertGreaterThan(cosine(swift, python), 0.99)`, sai lệch kps ≤ 2 px, `abs(liveness diff) <= 0.05`. Thiếu fixtures thì `XCTSkip` kèm hướng dẫn. Thêm test không cần fixtures: ảnh đen → `faces == 0`.
- [ ] Chạy `swift test --package-path ios/FaceCore`. Expected: FAIL (chưa có `FacePipeline`).
- [ ] Chạy `.venv/bin/python server/export_fixtures.py`, implement.
- [ ] Chạy lại: PASS, **0 skipped**. Nếu cosine < 0.99, sửa tiền xử lý, không hạ ngưỡng.
- [ ] Commit `feat(ios): on-device face pipeline with parity test`.

### Task 6: API client, kho bí mật, hàng đợi mã hoá

**Files:** Create `Sources/FaceCore/API/{APIClient,Models}.swift`, `Store/{SecretStore,KeychainStore,OfflineQueue,TemplateStore}.swift`, test tương ứng.

**Interfaces — Produces:**
- `protocol SecretStore { func get(_ key: String) -> Data?; func set(_ data: Data?, _ key: String) throws }` (`KeychainStore`, `MemoryStore`)
- `actor APIClient { init(baseURL:, session: URLSession, store: SecretStore) }`: `signup`, `login`, `enroll(frames: [Data])`, `template()`, `attendance(frame: Data)`, `batch(_:)`; lỗi `APIError.unauthorized | .offline | .noTemplate | .server(Int, String)`. JSON theo Task 2–4.
- `final class OfflineQueue { init(dbURL:, secrets:) throws }`: `add(_ item: PendingAttendance, frame: Data)`, `pending(userCode:) -> [PendingAttendance]`, `frame(clientID:) throws -> Data`, `complete(clientID:, result:)` (xoá frame, giữ dòng lịch sử), `history(userCode:)`, `wipe()`.

- [ ] Viết test: file DB không chứa 2 byte đầu JPEG `FF D8` của frame; mở lại queue vẫn đọc và giải mã được; `pending(userCode: "B")` rỗng khi chỉ A có lượt; `complete` xong `pending` giảm 1, `history` có status; URLProtocol giả: 401 → `.unauthorized`, lỗi mạng → `.offline`, 404 `no_template` → `.noTemplate`; multipart của `batch` có tên file bằng `client_id`.
- [ ] Chạy FAIL, implement (AES-GCM CryptoKit, khoá 256-bit trong `SecretStore`), chạy PASS.
- [ ] Commit `feat(ios): api client and encrypted offline queue`.

### Task 7: Logic điểm danh, đồng bộ, đăng ký theo hướng

**Files:** Create `Sources/FaceCore/Attendance/{AttendanceService,SyncService,Clock}.swift`, `Enrollment/PoseGuide.swift`, test tương ứng.

**Interfaces — Consumes:** Task 5, 6. **Produces:**
- `actor AttendanceService { func check(frame: BGRImage, jpeg: Data) async throws -> Outcome }`, `enum Outcome { case online(ServerResult), queued(similarity: Float), rejected(Reason) }`, `Reason: noFace, multipleFaces, tooSmall, blurry, spoof, mismatch, cooldown, noTemplate`
- `actor SyncService { func syncNow() async -> SyncReport }`
- `struct DeviceClock { now; monotonic (mach_continuous_time, giây); bootID (kern.bootsessionuuid) }`, inject được trong test
- `struct PoseGuide { static func pose(_ face: Face) -> (yaw: Float, pitch: Float); mutating func feed(_ face: Face?, imageSize:) -> Step }`

Online trước; chỉ chạy offline khi `APIError.offline`. Ngưỡng offline lấy từ template. Chống trùng máy tính trên cả lượt chờ lẫn lịch sử. `PoseGuide` dùng công thức `/api/pose` và hằng số của web: `YAW_FRONT=0.12`, `YAW_TURN=0.22`, `PITCH_DELTA=0.09`, `HOLD_OK=3`, `MIN_SIZE=0.15`, 6 bước như `client/index.html` (`STEPS`).

- [ ] Viết test (pipeline sau protocol `FaceAnalyzing` để giả): offline + đạt cả hai ngưỡng → `.queued`, queue tăng 1; similarity dưới ngưỡng → `.rejected(.mismatch)`, queue không đổi; lần hai trong 300 s → `.cooldown`; chưa có template → `.noTemplate`; sync 45 lượt gửi 3 lô (20/20/5); server không trả `client_id` nào thì lượt đó còn trong queue; `.offline` giữa lô 2 → lô 1 xong, còn 25; `.unauthorized` → queue nguyên, report `needsLogin`; hai `syncNow()` đồng thời chỉ gửi một lần; `PoseGuide` không qua bước "trái" khi `yaw = -0.3`, qua sau 3 khung `yaw = 0.3`.
- [ ] Chạy FAIL, implement, chạy PASS.
- [ ] Commit `feat(ios): offline attendance, sync and pose guide`.

### Task 8: App: đăng nhập, camera, đăng ký

**Files:** Create `ios/App/project.yml`, `Sources/{FaceApp,LoginView,CameraController,CameraPreview,EnrollView,AppModel}.swift`.

**Interfaces — Consumes:** Task 6, 7. **Produces:** `final class CameraController: ObservableObject { func start() async throws; var frames: AsyncStream<CGImage> }` (camera trước, ảnh đứng, **không** lật gương; chỉ preview lật); `@MainActor final class AppModel` giữ phiên, `APIClient`, các service.

`project.yml`: target `FaceAttendance`, iOS 16.0, package `../FaceCore`, resource 4 file `det_500m.onnx`, `w600k_mbf.onnx`, `MiniFASNetV2.onnx`, `MiniFASNetV1SE.onnx` từ `../../models`; Info.plist có `NSCameraUsageDescription`, `NSLocalNetworkUsageDescription`, `NSAllowsLocalNetworking`. URL server nhập ở màn hình đăng nhập (ví dụ `http://<ten-mac>.local:8000`); ngoài mạng nội bộ phải dùng HTTPS.

- [ ] Cài `xcodegen`, tải iOS platform (hỏi người dùng trước).
- [ ] Implement. Đăng ký chụp 6 ảnh cạnh dài 800 px, JPEG 0.9, gửi `enroll`, rồi tải template.
- [ ] `xcodegen --spec ios/App/project.yml && xcodebuild -project ios/App/FaceAttendance.xcodeproj -scheme FaceAttendance -destination 'generic/platform=iOS Simulator' build`. Expected: `** BUILD SUCCEEDED **`.
- [ ] Trên iPhone: tạo tài khoản, đăng ký 6 hướng, web hiện người đó với 6 mẫu.
- [ ] Commit `feat(ios): app shell, login and guided enrollment`.

### Task 9: App: điểm danh, lượt chờ, đồng bộ nền, đăng xuất

**Files:** Create `Sources/{AttendanceView,QueueView,Connectivity}.swift`. Modify `FaceApp.swift`, `project.yml` (`BGTaskSchedulerPermittedIdentifiers`).

**Interfaces — Consumes:** `AttendanceService`, `SyncService`, `OfflineQueue`.

- [ ] Implement: thanh trạng thái `Online` / `Offline · n lượt chờ gửi`; màn lượt chờ kèm lịch sử có lý do bị từ chối; đồng bộ khi mở app, khi `NWPathMonitor` báo có mạng, và qua `BGAppRefreshTask` (iOS không bảo đảm thời điểm chạy); tải lại template khi mở app và khi có mạng; đăng xuất khi còn lượt chờ thì cảnh báo, chỉ xoá template, token và queue khi xác nhận.
- [ ] Build như Task 8: `** BUILD SUCCEEDED **`.
- [ ] Trên iPhone: (a) online điểm danh → log web `online`; (b) chế độ máy bay, điểm danh, đợi quá 5 phút, điểm danh lại → 2 lượt chờ; (c) tắt app, bật mạng, mở app → cả hai `accepted`, `offline`; (d) giơ ảnh in/màn hình → bị chặn; (e) đăng xuất khi còn lượt chờ → có cảnh báo, chọn huỷ thì còn nguyên.
- [ ] Commit `feat(ios): attendance, queue and sync UI`.

### Task 10: Hiệu chỉnh ngưỡng và tài liệu

**Files:** Create `server/calibrate.py`. Modify `README.md`, `CLAUDE.md` (dòng "no test suite" và lệnh test).

- [ ] `calibrate.py <dir>` (mỗi người một thư mục con): in FAR, FRR của `mbf` cho ngưỡng 0.20–0.60 bước 0.02.
- [ ] Chạy trên ảnh thật của nhóm thử, đặt `MBF_MATCH_THRESHOLD` theo kết quả, ghi số đo vào README.
- [ ] README: cách chạy server cho iPhone, `TOKEN_SECRET`, lệnh test, cách build app, cảnh báo bảo mật spec 5.8.
- [ ] Chạy toàn bộ `pytest server/tests` và `swift test --package-path ios/FaceCore`: PASS.
- [ ] Commit `docs: calibration and iOS setup`.
