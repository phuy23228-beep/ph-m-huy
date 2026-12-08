# My Music (Flutter)

## Cài đặt
```
flutter create --org com.mymusic --project-name my_music .   # sinh thư mục android/ ios/ (giữ nguyên lib/ và pubspec.yaml)
flutter pub get
```

## Android (android/app/src/main/AndroidManifest.xml)
Thêm trước `<application>`:
```xml
<uses-permission android:name="android.permission.WAKE_LOCK"/>
<uses-permission android:name="android.permission.FOREGROUND_SERVICE"/>
<uses-permission android:name="android.permission.FOREGROUND_SERVICE_MEDIA_PLAYBACK"/>
```
Đổi `android:name` của `<activity>` thành `com.ryanheise.audioservice.AudioServiceActivity`, và thêm trong `<application>`:
```xml
<service android:name="com.ryanheise.audioservice.AudioService" android:foregroundServiceType="mediaPlayback" android:exported="true">
  <intent-filter><action android:name="android.media.browse.MediaBrowserService"/></intent-filter>
</service>
<receiver android:name="com.ryanheise.audioservice.MediaButtonReceiver" android:exported="true">
  <intent-filter><action android:name="android.intent.action.MEDIA_BUTTON"/></intent-filter>
</receiver>
```
`android/app/build.gradle`: `minSdkVersion 21` (hoặc `flutter.minSdkVersion`).

## iOS (ios/Runner/Info.plist)
```xml
<key>UIBackgroundModes</key><array><string>audio</string></array>
```
Rồi `cd ios && pod install`.

## Chạy / build
```
flutter run
flutter build apk --release
flutter build ipa --release
```

## Sao lưu / khôi phục / thống kê (Cài đặt)
- **Sao lưu**: tạo `my_music_backup_*.zip` (backup.json + music/ + covers/) rồi mở bảng chia sẻ để lưu vào Files/Drive/…
- **Khôi phục**: chọn file .zip; thư viện hiện tại bị thay thế (có hoàn tác tự động nếu lỗi giữa chừng).
- **Xuất/Nhập playlist**: file JSON, khớp bài hát theo mã băm nội dung.
- **Thống kê**: thời gian nghe thực tế được cộng dồn theo ngày (bảng `daily_stats`, DB nâng lên version 2, tự migrate).

## Crossfade / Equalizer
- **Chuyển bài mờ dần** (Cài đặt, 2–12 giây): fade-out cuối bài và fade-in đầu bài kế bằng cách điều khiển âm lượng (đường cong sin). Không chồng hai bài lên nhau, vì `just_audio_background` chỉ cho phép đúng một AudioPlayer.
- **Equalizer** (chỉ Android): bật/tắt, preset, chỉnh từng band; được áp lại mỗi khi nạp bài và lưu qua các lần mở app.
