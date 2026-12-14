# Funky Retro — Apple TV 4K (tvOS Native)

Ứng dụng native **SwiftUI + Libretro C/ObjC++ + Metal 4K + OpenGL ES 3.0 + CoreAudio + CoreHaptics** cho **Apple TV 4K (tvOS 17+)**, kết nối trực tiếp kho **Retro Arcade trên NAS** (`192.168.1.13:8130` / Tailscale) và máy chủ **Pokémon Anime Version** (`:4211`).

## Tính năng chính
- **18 core Libretro arm64 tvOS nhúng sẵn (không cần jailbreak / không cần JIT):**
  - **8/16-bit & Arcade 60fps (Metal 4K):** NES (`fceumm`), SNES (`snes9x`), GB/GBC (`gambatte`), GBA (`mgba`), Sega Genesis / Master System / Game Gear / SG-1000 (`genesis_plus_gx`), PC Engine (`mednafen_pce`), Atari 2600 (`stella2014`), Atari 5200 (`a5200`), Atari 7800 (`prosystem`), Atari Jaguar (`virtualjaguar`), Arcade & Neo Geo (`fbneo`, `mame2003_plus`, `fbalpha2012_cps1`, `fbalpha2012_cps2`).
  - **32-bit & Handheld 3D:** PlayStation 1 (`pcsx_rearmed`, hỗ trợ đổi đĩa `.m3u`), Nintendo DS (`melonds`, điều khiển cảm ứng bằng cần phải + R3/R2), Nintendo 64 (`mupen64plus_next` Cached Interpreter + OpenGL ES 3.0), PSP (`ppsspp` IR Interpreter + OpenGL ES 3.0 + `ppsspp-assets.zip`).
- **Bộ lọc hình ảnh 4K thời gian thực:** `Sharp 4K` (Sharp Bilinear chống răng cưa), `Pixel Gốc`, `CRT Cổ Điển` (scanlines ấm mắt), `Mịn`, cùng 3 chế độ tỉ lệ khung hình (`Tỉ lệ gốc`, `Toàn màn 16:9`, `Nguyên pixel`) và tự xoay màn hình dọc (Tate) cho game Arcade.
- **Đồng bộ Save 2 chiều lên NAS (an toàn với bộ đệm tvOS):**
  - **SRAM trong game** (và PSP `SAVEDATA`, NDS `.sav`, **Pokémon Anime Version** có khoá phiên & heartbeat): dùng chung 100% giữa Apple TV, trình duyệt Web, điện thoại, Mi Box, Chromecast và Anbernic.
  - **Save State (ảnh chụp trạng thái):** lưu lên NAS ở các ô riêng của Apple TV (`atv-auto`, `atv1`–`atv9`) kèm ảnh chụp JPEG 480px, không bao giờ ghi đè làm hỏng ô 32-bit của bản Web/Android.
  - Toàn bộ ROM chỉ lưu tạm trong `Caches/` (LRU, mặc định tối đa 6 GB).
- **Điều khiển tối ưu cho Apple TV:**
  - Tối đa **4 tay cầm Bluetooth** cùng lúc (PS5 DualSense, Xbox Wireless, Switch Pro, 8BitDo…), hỗ trợ **rung Haptics**, đảo nút A/B, mở menu nhanh bằng `Select + Start` hoặc `L3 + R3` hoặc nút `Home`.
  - Hỗ trợ **Siri Remote** cho các hệ 2 nút (NES, GB/GBC, SMS, GG, PCE, Atari 2600/7800): D-pad di chuyển, `OK = A`, `Play/Pause = B`, `Menu/Back` mở menu tạm dừng (có sẵn nút bấm `Start`/`Select`).
- **Top Shelf Extension:** Hiện ngay hàng **Tiếp tục chơi** và **Game Yêu Thích** trên màn hình chính Apple TV, bấm Play để vào thẳng game.

## Build `.ipa` tự động (0đ, không cần máy Mac)
1. Push thư mục `retro-tvos/` lên GitHub repo công khai (`furyfunky/funky-retro-tvos`).
   - Tuỳ chọn cấu hình GitHub Secrets để nạp thêm IP Tailscale mà không lộ trên repo công khai:
     - `RETRO_SERVERS_JSON`: `["http://192.168.1.13:8130","http://100.x.x.x:8130"]`
     - `POKEMON_SERVERS_JSON`: `["http://192.168.1.24:4211","http://100.x.x.x:4211"]`
2. GitHub Actions (`macos-26`) tự động:
   - Chạy **QC Stage 1** (kiểm thử SHA-1, GZIP, RASTATE, ZIP STORED & DEFLATE)
   - Tải 18 core `tvos-arm64` từ Libretro buildbot + `PPSSPP.zip`
   - Biên dịch app & Top Shelf bằng XcodeGen + `xcodebuild`
   - Chạy **QC Stage 2** (kiểm tra `default.metallib`, `Assets.car`, `TopShelf.appex`, và toàn bộ 18 core về kiến trúc `arm64 TVOS`, thư viện phụ thuộc `otool -L`, không sót `_CodeSignature`, đủ ký hiệu C ABI `retro_*`)
   - Đóng gói `FunkyRetro-AppleTV.ipa` và xuất bản ở **Releases (`latest`)**.
3. Mở **`atvloadly`** (`http://192.168.1.24:5533`) → chọn Apple TV → cài `FunkyRetro-AppleTV.ipa` hoặc thêm nguồn GitHub Release để tự cập nhật & tự gia hạn mỗi 7 ngày.
