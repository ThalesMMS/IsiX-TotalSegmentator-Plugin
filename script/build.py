#!/usr/bin/env python3
#  Copyright (c) 2026 Thales Matheus M Santos (ThalesMMS)
#
#  This file is free software: you can redistribute it and/or modify it under the
#  terms of the GNU Lesser General Public License as published by the Free
#  Software Foundation, version 3 of the License.
#
#  It is distributed in the hope that it will be useful, but WITHOUT ANY
#  WARRANTY; without even the implied warranty of MERCHANTABILITY or FITNESS FOR
#  A PARTICULAR PURPOSE. See the GNU Lesser General Public License for details.
"""Build TotalSegmentator.isixplugin.

    script/build.py [--configuration Release|Debug] [--sdk SDK] [--arch arm64|universal]
                    [--output build/Products] [--build-dir build] [--sign IDENTITY] [--dsyms FOLDER]

1. xcodebuild builds the engine (Package.swift: the plug-in's engine, the
   TotalSegmentator-Swift engine of the submodule, MLX and their dependencies)
   for arm64 and macOS 15, which also compiles MLX's Metal library: the
   command line of SwiftPM does not compile Metal.
2. swiftc compiles Plugin/Sources against the IsiXPluginKit SDK into the
   bundle's executable, a Mach-O bundle that links the engine's objects
   statically, links IsiXPluginKit without carrying it, and exports no symbol.
3. The bundle receives MLX's Metal library as Contents/Resources/mlx.metallib,
   the engine's catalogs (TotalSegmentatorSwift_TotalSegmentatorCore.bundle),
   the strings of Plugin/Resources and the licence texts, and is signed (ad hoc
   by default) and checked as IsiX checks a plug-in before loading it.

MLX runs only on Apple silicon: the engine is built for arm64 alone. By default
the plug-in is too, and an IsiX running as x86_64 refuses it without loading
it. With --arch universal (the SDK must then carry IsiXPluginKit for x86_64),
the executable gains an x86_64 slice compiled from the same sources without
the engine, whose command says that TotalSegmentator needs Apple silicon (or
that IsiX runs under Rosetta): what a universal IsiX carries.

--dsyms compiles the plug-in's Swift with debug information and writes
<FOLDER>/TotalSegmentator.isixplugin.dSYM, outside the bundle, for every slice.
--build-dir is where the engine's build and the staging go (build/ by default).

The build needs Xcode with Swift 6.3 or later and its Metal toolchain
(`xcodebuild -downloadComponent MetalToolchain`).
"""
from pathlib import Path
import argparse
import json
import plistlib
import re
import shutil
import subprocess
import sys

ROOT = Path(__file__).resolve().parents[1]
NAME = 'TotalSegmentator'
MODULE = 'IsiXTotalSegmentator'
SCHEME = 'IsiXTotalSegmentator'  # the scheme xcodebuild makes for the package
MINIMUM_SYSTEM = '15.0'
CORE_BUNDLE = 'TotalSegmentatorSwift_TotalSegmentatorCore.bundle'
METAL_BUNDLE = 'mlx-swift_Cmlx.bundle'
# The engine's objects, as xcodebuild leaves one per Swift package target in the products folder.
OBJECTS = ['TotalSegmentatorPluginEngine', 'TotalSegmentatorMLXPipeline', 'TotalSegmentatorMLX',
           'TotalSegmentatorCore', 'MLX', 'Cmlx', 'Numerics', 'RealModule', 'ComplexModule', '_NumericsShims']


def run(command, cap, **options):
    print('$', ' '.join(map(str, command))[:240], flush=True)
    return subprocess.run(list(map(str, command)), check=True, timeout=cap, **options)


def fail(message):
    sys.exit(f'build.py: {message}')


def check_toolchain():
    version = subprocess.run(['xcrun', 'swiftc', '--version'], capture_output=True, text=True, timeout=60).stdout
    found = re.search(r'Swift version (\d+)\.(\d+)', version)
    if not found or (int(found.group(1)), int(found.group(2))) < (6, 3):
        fail(f'MLX needs Swift 6.3 or later; xcrun swiftc is: {version.splitlines()[0] if version else "missing"}')
    if not (ROOT / 'Vendor/TotalSegmentator-Swift/MLX/Package.swift').exists():
        fail('the engine is missing: git submodule update --init')


def build_engine(configuration, build):
    """The engine's objects, modules and resource bundles, in <build>/engine/Products/<configuration>."""
    log = build / 'engine' / 'xcodebuild.log'
    log.parent.mkdir(parents=True, exist_ok=True)
    with open(log, 'w') as output:
        try:
            run(['xcodebuild', '-scheme', SCHEME, '-configuration', configuration,
                 '-destination', 'platform=macOS,arch=arm64', '-derivedDataPath', build / 'engine' / 'DerivedData',
                 '-skipPackagePluginValidation', '-skipMacroValidation',
                 'MACOSX_DEPLOYMENT_TARGET=15.0', 'ONLY_ACTIVE_ARCH=YES', 'ARCHS=arm64',
                 f'SYMROOT={build / "engine" / "Products"}', f'OBJROOT={build / "engine" / "Intermediates"}', 'build'],
                3600, cwd=ROOT, stdout=output, stderr=subprocess.STDOUT)
        except subprocess.CalledProcessError:
            tail = log.read_text(errors='replace').splitlines()[-30:]
            fail('xcodebuild failed; the end of ' + str(log) + ':\n' + '\n'.join(tail))
    products = build / 'engine' / 'Products' / configuration
    missing = [name for name in OBJECTS if not (products / f'{name}.o').exists()]
    if missing:
        fail(f'xcodebuild left no object for {", ".join(missing)} in {products}')
    for bundle in (CORE_BUNDLE, METAL_BUNDLE):
        if not (products / bundle).is_dir():
            fail(f'xcodebuild left no {bundle} in {products}')
    return products


def compile_plugin(configuration, sdk, products, build, staging, archs, debug):
    """The bundle's executable: the arm64 slice links the engine; an x86_64 slice, when asked for, is the same
    sources without it (TotalSegmentatorPlugin.swift says what it does there). Returns the executable and, with
    `debug`, the dSYM swiftc made beside each slice: it holds the DWARF of the plug-in's objects, which swiftc
    deletes once it has linked, and of the engine's."""
    checkouts = build / 'engine' / 'DerivedData' / 'SourcePackages' / 'checkouts'
    maps = sorted((build / 'engine' / 'Intermediates' / 'GeneratedModuleMaps').glob('*.modulemap'))
    includes = [checkouts / 'mlx-swift' / 'Source' / 'Cmlx' / 'include',
                checkouts / 'swift-numerics' / 'Sources' / '_NumericsShims' / 'include']
    binary = staging / 'Contents' / 'MacOS' / MODULE
    binary.parent.mkdir(parents=True)
    optimize = ['-O'] if configuration == 'Release' else ['-Onone']
    symbols = ['-g'] if debug or configuration != 'Release' else []
    slices = []
    for arch in archs:
        output = build / 'slices' / f'{MODULE}-{arch}'
        if Path(f'{output}.dSYM').exists():
            shutil.rmtree(f'{output}.dSYM')
        output.parent.mkdir(parents=True, exist_ok=True)
        engine = []
        if arch == 'arm64':
            engine = ['-I', products, *(flag for folder in includes for flag in ('-Xcc', f'-I{folder}')),
                      *(flag for module_map in maps for flag in ('-Xcc', f'-fmodule-map-file={module_map}')),
                      '-lc++', '-framework', 'Metal', '-framework', 'Accelerate',
                      *(products / f'{name}.o' for name in OBJECTS)]
        run(['xcrun', 'swiftc', '-module-name', MODULE, '-parse-as-library', '-swift-version', '6',
             '-target', f'{arch}-apple-macos{MINIMUM_SYSTEM}', *optimize, *symbols,
             '-F', sdk, '-framework', 'IsiXPluginKit', '-framework', 'AppKit',
             '-Xlinker', '-bundle', '-Xlinker', '-dead_strip',
             '-Xlinker', '-exported_symbols_list', '-Xlinker', ROOT / 'Config' / 'Exports.exp',
             '-o', output, *sorted((ROOT / 'Plugin' / 'Sources').glob('*.swift')), *engine], 1800)
        slices.append(output)
    run(['xcrun', 'lipo', '-create', *slices, '-output', binary], 300)
    dsyms = [Path(f'{path}.dSYM') for path in slices]
    if debug and not all(dsym.is_dir() for dsym in dsyms):
        fail(f'swiftc -g left no dSYM beside {[str(path) for path in slices]}')
    return binary, dsyms if debug else []


def write_dsym(slices, folder):
    """The debug symbols of every slice, as <folder>/<bundle>.dSYM, outside the bundle: the dSYM of the first
    slice, its DWARF replaced by the DWARF of all of them."""
    target = Path(folder).resolve() / f'{NAME}.isixplugin.dSYM'
    target.parent.mkdir(parents=True, exist_ok=True)
    if target.exists():
        shutil.rmtree(target)
    shutil.copytree(slices[0], target)
    dwarf = target / 'Contents' / 'Resources' / 'DWARF'
    for item in dwarf.iterdir():
        item.unlink()
    parts = [next((dsym / 'Contents' / 'Resources' / 'DWARF').iterdir()) for dsym in slices]
    run(['xcrun', 'lipo', '-create', *parts, '-output', dwarf / MODULE], 300)
    return target


def license_texts(build, resources):
    """The licence of the plug-in and of each component it carries, and a notice that lists them."""
    checkouts = build / 'engine' / 'DerivedData' / 'SourcePackages' / 'checkouts'
    engine = ROOT / 'Vendor' / 'TotalSegmentator-Swift'
    texts = {
        'IsiX TotalSegmentator/LICENSE.txt': ROOT / 'LICENSE',
        'IsiX TotalSegmentator/COPYING.LESSER.txt': ROOT / 'COPYING.LESSER',
        'IsiX TotalSegmentator/COPYING.txt': ROOT / 'COPYING',
        'TotalSegmentator-Swift/LICENSE.txt': engine / 'LICENSE',
        'TotalSegmentator-Swift/NOTICE.txt': engine / 'NOTICE',
        'mlx-swift/LICENSE.txt': checkouts / 'mlx-swift' / 'LICENSE',
        'MLX/LICENSE.txt': checkouts / 'mlx-swift' / 'Source' / 'Cmlx' / 'mlx' / 'LICENSE',
        'swift-numerics/LICENSE.txt': checkouts / 'swift-numerics' / 'LICENSE.txt',
    }
    folder = resources / 'Licenses'
    for name, source in texts.items():
        if not source.is_file():
            fail(f'the licence text {source} is missing')
        target = folder / name
        target.parent.mkdir(parents=True, exist_ok=True)
        shutil.copyfile(source, target)
    shutil.copyfile(ROOT / 'NOTICE', folder / 'NOTICE.txt')


def assemble(binary, products, staging, build):
    contents = staging / 'Contents'
    info = plistlib.loads((ROOT / 'Plugin' / 'Info.plist').read_bytes())
    if info['CFBundleExecutable'] != MODULE or not info['NSPrincipalClass'].startswith(MODULE + '.'):
        fail(f'Info.plist must name the executable {MODULE} and a class of the module {MODULE}')
    (contents / 'Info.plist').write_bytes(plistlib.dumps(info))
    resources = contents / 'Resources'
    resources.mkdir()
    # MLX looks for its library where the plug-in points it (GPU.metallib), not in a bundle of its own: a
    # mlx-swift_Cmlx.bundle in the plug-in could be found by another plug-in's MLX, or another's by this one.
    shutil.copyfile(products / METAL_BUNDLE / 'Contents' / 'Resources' / 'default.metallib', resources / 'mlx.metallib')
    # The engine finds its catalogs through Bundle.module, which looks beside the class that holds them: the
    # plug-in's own Resources.
    shutil.copytree(products / CORE_BUNDLE, resources / CORE_BUNDLE, symlinks=True)
    for item in (ROOT / 'Plugin' / 'Resources').iterdir():
        if item.is_dir():
            shutil.copytree(item, resources / item.name)
    license_texts(build, resources)


def check(bundle, archs):
    """What IsiX checks before it loads a plug-in, and what this one must be, slice by slice."""
    binary = bundle / 'Contents' / 'MacOS' / MODULE
    found = subprocess.run(['lipo', '-archs', binary], capture_output=True, text=True, timeout=60).stdout.split()
    if sorted(found) != sorted(archs):
        fail(f'the executable is {found}, not {archs}')
    for arch in archs:
        linked = subprocess.run(['otool', '-arch', arch, '-L', binary], capture_output=True, text=True,
                                timeout=60).stdout.splitlines()[1:]
        foreign = [line.strip() for line in linked
                   if not line.strip().startswith(('/usr/lib/', '/System/Library/', '@rpath/IsiXPluginKit.framework/'))]
        if foreign:
            fail(f'the {arch} slice links libraries IsiX does not provide: {foreign}')
        if not any('@rpath/IsiXPluginKit.framework/' in line for line in linked):
            fail(f'the {arch} slice does not link IsiXPluginKit')
        exported = subprocess.run(['nm', '-arch', arch, '-gU', binary], capture_output=True, text=True,
                                  timeout=120).stdout.split('\n')
        exported = [line for line in exported if line.strip() and not line.split()[-1].startswith('__mh_')]
        if exported:
            fail(f'the {arch} slice exports {len(exported)} symbols, for example {exported[:3]}')
    if list(bundle.rglob('IsiXPluginKit.framework')):
        fail('the bundle carries a copy of IsiXPluginKit')
    run(['codesign', '--verify', '--strict', '--deep', bundle], 300)


def main():
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument('--configuration', choices=['Release', 'Debug'], default='Release')
    parser.add_argument('--sdk', type=Path, default=ROOT / 'SDK', help='the folder of IsiXPluginKit.framework')
    parser.add_argument('--arch', choices=['arm64', 'universal'], default='arm64',
                        help='universal adds an x86_64 slice without the engine')
    parser.add_argument('--output', type=Path, default=ROOT / 'build' / 'Products')
    parser.add_argument('--build-dir', type=Path, default=ROOT / 'build', help='the engine\'s build and the staging')
    parser.add_argument('--sign', default='-', help='a signing identity; ad hoc by default')
    parser.add_argument('--dsyms', type=Path, metavar='FOLDER', help='write the debug symbols there')
    args = parser.parse_args()
    sdk = args.sdk.resolve()
    if not (sdk / 'IsiXPluginKit.framework').is_dir():
        fail(f'no IsiXPluginKit.framework in {sdk}')
    archs = ['arm64', 'x86_64'] if args.arch == 'universal' else ['arm64']
    interfaces = sdk / 'IsiXPluginKit.framework' / 'Modules' / 'IsiXPluginKit.swiftmodule'
    missing = [arch for arch in archs if not (interfaces / f'{arch}-apple-macos.swiftinterface').is_file()]
    if missing:
        fail(f'the IsiXPluginKit of {sdk} has no interface for {", ".join(missing)}')
    check_toolchain()
    build = args.build_dir.resolve()
    products = build_engine(args.configuration, build)
    staging = build / 'staging' / f'{NAME}.isixplugin'
    if staging.exists():
        shutil.rmtree(staging)
    binary, slice_dsyms = compile_plugin(args.configuration, sdk, products, build, staging, archs,
                                         debug=bool(args.dsyms))
    if args.dsyms:
        write_dsym(slice_dsyms, args.dsyms)
    assemble(binary, products, staging, build)
    run(['codesign', '--force', '--sign', args.sign, '--timestamp=none', staging], 300)
    check(staging, archs)
    output = args.output.resolve() / f'{NAME}.isixplugin'
    output.parent.mkdir(parents=True, exist_ok=True)
    if output.exists():
        shutil.rmtree(output)
    shutil.copytree(staging, output, symlinks=True)
    size = sum(path.stat().st_size for path in output.rglob('*') if path.is_file())
    print(json.dumps({'bundle': str(output), 'bytes': size,
                      'executableBytes': (output / 'Contents' / 'MacOS' / MODULE).stat().st_size}, indent=1))


if __name__ == '__main__':
    main()
