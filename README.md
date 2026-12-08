# IsiX TotalSegmentator

A plug-in for [IsiX DICOM Viewer](https://github.com/ThalesMMS/IsiX-DICOM-Viewer-macOS) that segments the 117
structures of the TotalSegmentator `total` task on a CT series, on the GPU of the Mac, without Python. The result
is laid over the series as a mask, in the 2D viewer and in the MPR planes, and saved as a DICOM segmentation series
(label map) of the study.

**Experimental.** The results are not validated for clinical use and are not meant for diagnosis.

## Requirements

- A Mac with Apple silicon. MLX runs only there. The default build is `arm64` alone, and IsiX running on an Intel
  Mac, or under Rosetta, refuses it without loading it; a universal build (`--arch universal`) loads there, and its
  command says why it cannot segment.
- macOS 15 or later.
- IsiX DICOM Viewer after 6.1.2: the plug-in reads the viewer's volume and lays masks over it (capabilities
  `viewer.volume`, `viewer.mask` and `dicom.seg` of IsiXPluginKit API 1). An earlier IsiX refuses it and its Plugins
  window says which capability it lacks.
- About 2 to 3 GB of free memory while it runs, and 320 MB of disk for the models of the standard resolution (35 MB for the fast one).

## Use

Open a CT series and choose **Plugins › ROI Tools › TotalSegmentator…**. The plug-in checks the series first: a CT whose slices
are parallel and evenly spaced. Then it offers the resolutions:

| Resolution | Models | Download |
| --- | --- | --- |
| Standard, 1.5 mm | 5 | 312 MB |
| Fast, 3 mm | 1 | 33 MB |

Nothing is downloaded until you click **Download … and Segment**. The models come from the releases of
[TotalSegmentator-MLX](https://github.com/ThalesMMS/TotalSegmentator-MLX), one file range at a time; every file is
checked against the size and SHA-256 of the catalog compiled into the plug-in before it is installed, and an
interrupted download resumes where it stopped. The images never leave the Mac.

The run is listed in IsiX's Activity window, with its progress, and can be cancelled there. When it ends, the
structures found are laid over the series (one colour each, with their names) and saved as a segmentation series
of the study, named *TotalSegmentator (experimental)*.

**Plugins › Others › TotalSegmentator Licenses and Models…** shows the licences of the plug-in, of what it links and of
the downloaded models, where the models are, and deletes them.

The models are kept in `~/Library/Application Support/IsiX/TotalSegmentator/Models` (in the application's
container when IsiX is sandboxed). The environment variable `ISIX_TOTALSEGMENTATOR_MODELS` replaces that folder.

## Build

Xcode with Swift 6.3 or later and its Metal toolchain (`xcodebuild -downloadComponent MetalToolchain`).

```sh
git clone --recurse-submodules https://github.com/ThalesMMS/IsiX-TotalSegmentator-Plugin.git
cd IsiX-TotalSegmentator-Plugin
python3 script/build.py        # build/Products/TotalSegmentator.isixplugin
swift test                     # the engine's tests, without IsiX
```

`script/build.py` builds the engine with `xcodebuild` (the command line of SwiftPM does not compile MLX's Metal
library), compiles `Plugin/Sources` against the IsiXPluginKit SDK in `SDK/`, links the engine statically into the
plug-in's executable, and puts MLX's Metal library in `Contents/Resources/mlx.metallib`. The plug-in exports no
symbol and carries no copy of IsiXPluginKit. The bundle is signed ad hoc, which is enough on the Mac that built it;
`--sign` takes another identity.

`--arch universal` adds an `x86_64` slice compiled from the same sources without the engine, for an IsiX that is
itself universal; it needs an SDK whose IsiXPluginKit has `x86_64` (`--sdk`). `--dsyms FOLDER` writes the debug
symbols of every slice there, outside the bundle.

To install, copy `TotalSegmentator.isixplugin` into `~/Library/Application Support/IsiX/Plugins/` and restart IsiX.

## Layout

| Path | What |
| --- | --- |
| `Plugin/` | The plug-in: its entry class, the command, the window that offers the resolutions, the licences window, its Info.plist and its strings (English, Brazilian Portuguese). |
| `Engine/` | What runs the models and turns their labels into a mask, without IsiXPluginKit: the grid of the series, the plan of downloads, the run and its progress. `swift test` checks it. |
| `Vendor/TotalSegmentator-Swift` | The engine that runs TotalSegmentator with MLX, as a submodule at a fixed revision. |
| `SDK/` | The IsiXPluginKit SDK the plug-in compiles against. |
| `script/build.py` | The build. |

## Licence

Copyright © 2026 Thales Matheus Mendonça Santos. IsiX TotalSegmentator is free software under the GNU Lesser
General Public License, version 3 (LGPL-3.0-only), without any warranty: the notice is in [`LICENSE`](LICENSE),
the licence in [`COPYING.LESSER`](COPYING.LESSER) and the GNU General Public License it incorporates in
[`COPYING`](COPYING). The engine, MLX, swift-numerics and the models keep their own licences, listed in
[`NOTICE`](NOTICE).

TotalSegmentator is the work of Jakob Wasserthal and contributors. If you use its results in research, cite:
Wasserthal J, Breit H-C, Meyer MT, et al. TotalSegmentator: Robust Segmentation of 104 Anatomic Structures in CT
Images. *Radiology: Artificial Intelligence* 2023;5(5):e230024.
