# giovchat_pickers

The system photo picker and document picker for the Giov chat ([`giovchat`](https://pub.dev/packages/giovchat)), ready to pass as `GiovChat(attachmentPicker: ...)`.

Flutter has no picker of its own, so reaching these system screens takes plugins: [`image_picker`](https://pub.dev/packages/image_picker) for photos and [`file_picker`](https://pub.dev/packages/file_picker) for documents. They live in this add-on so the core `giovchat` package has no plugin dependencies (and apps that never take attachments never link the photo-library code on iOS). Without a picker the chat hides its attach button.

```yaml
dependencies:
  giovchat: ^0.3.0
  giovchat_pickers: ^0.1.0
```

```dart
import 'package:giovchat/giovchat.dart';
import 'package:giovchat_pickers/giovchat_pickers.dart';

Widget build(BuildContext context) => GiovChat(
      tenantKey: 'YOUR_WORKSPACE_ID',
      attachmentPicker: giovSystemPicker(context),
    );
```

When only images are allowed the attach button opens the photo library; for other types it opens the document picker; when both are allowed a small sheet asks "Image or Attachment" (its two labels follow the device language; pass `strings: resolveGiovStrings(locale: 'fr')` to match the chat's `locale`). The chat checks what was picked against the agent's policy (type, size, up to 5 files) and shows the usual message for anything it refuses, including "up to N files" when a pick holds too many. A picked document is read again from its path for every upload attempt, so a retry after a 401 or a second Send works; on the web the bytes are kept.

## Platform setup

| Platform | What to add |
|---|---|
| iOS, `ios/Runner/Info.plist` | `NSPhotoLibraryUsageDescription` (the photo picker, and `image_picker` on iOS 13 and older); `NSCameraUsageDescription` and `NSMicrophoneUsageDescription` only if your own code lets people take photos or record video. App Review rejects an app that links the photo code without the string, so add it even though the iOS 14+ photo picker runs outside your app. |
| iOS, `ios/Podfile` | `file_picker` links code for photos, audio and documents. The add-on only uses documents, so turn the rest off in `post_install` with `config.build_settings['GCC_PREPROCESSOR_DEFINITIONS'] ||= ['$(inherited)', 'PICKER_MEDIA=0', 'PICKER_AUDIO=0']`. `PICKER_MEDIA=0` is the one that removes the photo-library code and its purpose-string requirement from `file_picker`; `image_picker` still needs the `Info.plist` string above for the photo picker. |
| Android, `AndroidManifest.xml` | Nothing for the pickers themselves: no storage or media permission is needed (photo picker and `ACTION_OPEN_DOCUMENT`). On Android 12 and older, add the Play-services photo-picker backport to your `<application>` so `image_picker` shows the same picker: a `<service android:name="com.google.android.gms.metadata.ModuleDependencies" android:enabled="false" android:exported="false"><intent-filter><action android:name="com.google.android.gms.metadata.MODULE_DEPENDENCIES"/></intent-filter><meta-data android:name="photopicker_activity:0:required" android:value=""/></service>` (needs `xmlns:tools` and `tools:ignore="MissingClass"` on it). Without it, older phones fall back to the document picker. |
| macOS, both `.entitlements` files | `com.apple.security.files.user-selected.read-only` |
| Web | Works; picked files come back as bytes. |

Example `Info.plist` entries:

```xml
<key>NSPhotoLibraryUsageDescription</key>
<string>Choose photos to send in the support chat.</string>
```

And in `ios/Podfile`:

```ruby
post_install do |installer|
  installer.pods_project.targets.each do |target|
    flutter_additional_ios_build_settings(target)
    target.build_configurations.each do |config|
      config.build_settings['GCC_PREPROCESSOR_DEFINITIONS'] ||= ['$(inherited)', 'PICKER_MEDIA=0', 'PICKER_AUDIO=0']
    end
  end
end
```

## Your own picker

`giovSystemPicker` is a plain `GiovAttachmentPicker`. For other sources build your own from `GiovPickedFile.bytes` or `GiovPickedFile.stream` (the stream function must return a fresh stream on every call: the upload reads the file once per attempt). To test code around it, pass a `GiovPickerDriver` to `giovSystemPicker(context, driver: ...)`.
