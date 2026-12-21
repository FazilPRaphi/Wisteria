# 🌸 Wisteria

Offline-first clinical workflow tooling for patient records, medical examinations, local AI inference, and a doctor-facing workspace built with Flutter.

![Project Wisteria Banner](assets/wisteria_banner.png)

[![Flutter](https://img.shields.io/badge/Flutter-3.12%2B-02569B?style=for-the-badge&logo=flutter&logoColor=white)](https://flutter.dev/)
[![Platform](https://img.shields.io/badge/Platform-Windows%20Desktop-0078D4?style=for-the-badge&logo=windows&logoColor=white)](https://learn.microsoft.com/en-us/windows/)
[![Database](https://img.shields.io/badge/Database-Drift%20%2B%20SQLite-003B57?style=for-the-badge&logo=sqlite&logoColor=white)](https://drift.simonbinder.eu/)
[![AI](https://img.shields.io/badge/AI-Local%20Inference-0796AF?style=for-the-badge)](https://onnxruntime.ai/)
[![Status](https://img.shields.io/badge/Status-Active%20Development-C96A83?style=for-the-badge)](https://github.com/FazilPRaphi/Wisteria)

## Overview

Wisteria is a Flutter-based clinical workstation intended for offline-first workflows in a healthcare setting. It focuses on keeping patient records and examination data local to the machine while offering lightweight AI-assisted tools for image analysis and local conversational assistance.

The project is designed for academic and prototype use. It is not a certified medical device and should not be used as a standalone diagnostic tool.

## Features

- Patient registration, searching, and record management
- Medical history and examination tracking
- Doctor profile and clinic information management
- Local storage of patient and exam data using Drift + SQLite
- Medical image handling and local file storage
- ONNX-based inference for bundled medical image models
- WisChat integration with a local Ollama service
- Light and dark theme support
- Desktop-first interface optimized for clinical review workflows

## Current capabilities

- Patient onboarding and record review
- Examination creation and note capture
- Local AI model testing for chest X-ray and brain MRI workflows
- Local LLM conversation support through Ollama
- Settings and runtime information screens
- Offline-first data storage and local processing

## Important note

Wisteria is under active development. Medical image analysis and AI-generated suggestions are intended to support clinical review, not replace the judgement of a qualified healthcare professional.

## Tech stack

| Technology | Purpose |
| --- | --- |
| Flutter | UI framework for cross-platform app development |
| Dart | Application language |
| Drift | Typed local database layer |
| SQLite | Local relational database storage |
| ONNX Runtime | Local model inference |
| Ollama | Local LLM service for WisChat |
| Flutter Markdown | Rendering chat responses in Markdown |
| path_provider | Local file and app-data access |
| file_picker | File selection and import workflows |
| image | Image processing helpers |
| pdfrx | PDF-related functionality |

## Architecture overview

```mermaid
flowchart TD
    A[Flutter App] --> B[Workspace]
    A --> C[Doctor & System]
    A --> D[WisChat]
    B --> E[Patients and Examinations]
    C --> F[Doctor Profile and Settings]
    C --> G[Model Catalog]
    E --> H[Drift Data Layer]
    H --> I[(SQLite Database)]
    E --> J[Medical Image Storage]
    G --> K[ONNX Runtime]
    K --> L[Bundled ONNX Models]
    D --> M[Local Ollama Service]
    D --> N[Local Conversation Files]
```

## Project structure

```text
Wisteria/
├── android/                  # Android project files
├── ios/                      # iOS project files
├── linux/                    # Linux desktop project files
├── macos/                    # macOS desktop project files
├── windows/                  # Windows desktop project files
├── web/                      # Web project files
├── assets/
│   ├── images/
│   ├── logo/
│   └── models/
│       ├── brain_tumor_resnet18.onnx
│       ├── dr_resnet18.onnx
│       ├── pneumonia_resnet18.onnx
│       └── evaluation_report.json
├── lib/
│   ├── core/                 # Database, services, models, storage, theme
│   ├── features/             # Patient, examination, model and UI modules
│   ├── app_shell.dart
│   └── main.dart
├── test/
│   ├── widget_test.dart
│   ├── offline_model_verification_test.dart
│   └── diabetic_retinopathy_model_test.dart
├── analysis_options.yaml
├── pubspec.yaml
├── pubspec.lock
├── README.md
├── LICENSE
└── .gitignore
```

## Getting started

### Prerequisites

For desktop development on Windows, install:

- [Flutter SDK](https://docs.flutter.dev/get-started/install)
- [Git](https://git-scm.com/downloads)
- [Visual Studio 2022](https://visualstudio.microsoft.com/) with the Desktop development with C++ workload

Optional for AI features:

- [Ollama](https://ollama.com/) for WisChat, structured document extraction and examination insights
- A compatible local model such as `gemma3:4b`

### 1. Clone the repository

```bash
git clone https://github.com/FazilPRaphi/Wisteria.git
cd Wisteria
```

### 2. Install Flutter and Windows OCR dependencies

```powershell
flutter pub get
.\tool\setup_windows_ocr.ps1
```

The setup script checks for OpenCV 4.12.0 under `.windows-deps`. On a new machine it downloads the Windows archive and verifies its SHA-256 checksum before extraction. For offline setup, place the archive at `.windows-deps/opencv-4.12.0-windows.exe` before running the script. The Windows build packages the OpenCV DLL, a shared ONNX Runtime and the [PaddleOCR assets](assets/ocr/NOTICE.txt).

### 3. Verify the environment

```bash
flutter doctor
```

Resolve any issues reported by Flutter before running the app.

### 4. Run the app

```bash
flutter run -d windows
```

### 5. Configure local AI features

Install Ollama and pull the model used by the app:

```bash
ollama pull gemma3:4b
```

Start Ollama locally on `http://localhost:11434`. If Ollama is unavailable, imported files remain in the patient's record. Use **Retry Extraction** after the model becomes available.

## Medical History & Trends

1. Open a patient and choose **Medical History & Trends**. Select **Import Medical Document** to add one or more PDFs, PNGs or JPEGs.
2. Review the extracted text, identity, dates, findings and units against the original. **Save Draft** keeps corrections for later. **Save Verified Record** makes the reviewed information eligible for examination context.
3. Use **Clinical Timeline** to review dated events. **Trends** requires verified numerical results with the same test name and unit on at least two clinical dates.
4. In a new or existing examination, select the history window and any older verified documents. **Generate clinical insight** saves a draft and the source snapshots used to generate it. Check the draft against those snapshots before relying on it.

## Testing

Run the Flutter tests with:

```bash
flutter test
```

Focused checks can also be run on individual files, for example:

```bash
flutter test test/widget_test.dart
flutter test test/medical_history_test.dart
flutter test test/offline_model_verification_test.dart
```

## Local data and privacy

Wisteria stores clinical information locally on the device. The app uses local SQLite storage for patient and examination data, while model and chat-related data are kept in local application storage paths.

Schema version 5 adds medical document metadata, text and review state. Original files live under the application support directory in `Wisteria/patients/<patient-id>/documents/<document-id>/`. Back up both the database and this directory. Deleting a document removes its managed copy and leaves the selected source file intact. A saved examination citation blocks deletion to preserve evidence.

Important reminders:

- Data remains local unless you explicitly export or back it up
- AI output should be reviewed by a qualified clinician before acting on it
- Do not use real patient data in development or testing environments
- Keep the device, backups, and local files protected and access-controlled

## Contributing

Contributions are welcome. To contribute:

1. Fork the repository or create a branch from the current main branch
2. Make your change with clear, focused edits
3. Run relevant tests and validate the app behavior
4. Submit a pull request with a description of the change and testing performed

Please avoid committing sensitive patient information, credentials, secrets, or other personal data.

## License

This project is licensed under the MIT License. See [LICENSE](LICENSE) for details.

---

<div align="center">

Built with care for offline-first clinical workflows.

🌸 Project Wisteria

</div>
