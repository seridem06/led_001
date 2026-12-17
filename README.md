# Letrero LED

```
letrero-led/
├─ web/index.html     → versión web (un solo archivo)
├─ app/               → app Flutter para Android
│  ├─ lib/main.dart
│  └─ pubspec.yaml
└─ .vscode/           → configuración de ejecución
```

## Web
Abre la carpeta en VS Code → clic derecho en `web/index.html` → **Open with Live Server**.
(O doble clic en `index.html` para abrirlo en el navegador.)

## Android (solo la primera vez)
```powershell
cd app
flutter create . --org com.seridem06 --platforms android --project-name letrero_led
flutter pub get
```
`flutter create .` solo genera la carpeta `android/`; no toca `lib/main.dart`.

## Ejecutar
Conecta el celular (depuración USB) → **F5** → "Letrero LED (Android)".

## APK
```powershell
cd app
flutter build apk --release
```
Sale en `app/build/app/outputs/flutter-apk/app-release.apk`.
