#!/usr/bin/env python3 -B
"""ONNX Runtime for the speech code in Shared/Speech: Microsoft's official NuGet package Microsoft.ML.OnnxRuntime
(nuget.org, one of the distributions onnxruntime.ai names), checked by the SHA-512 that NuGet's catalog gives for it.

  python3 -B Shared/Speech/onnxruntime.py --mac DIR   lib/libonnxruntime.1.dylib (osx-arm64, saved under its install
                                                      name) and include/*.h (the C API) into DIR — Clodex for Mac
  python3 -B Shared/Speech/onnxruntime.py --ios DIR   runtimes/ios/native/onnxruntime.xcframework (a static library with
                                                      the C API and the Core ML provider) into DIR — an iPhone app

Nothing is downloaded when DIR already has the files. 25.11.2026: the Swift package and the CocoaPods archive of
Microsoft were unreachable (github.com/microsoft/onnxruntime 404, download.onnxruntime.ai with a certificate of another
name), NuGet answered.
"""
import base64
import gzip
import hashlib
import io
import json
from pathlib import Path
import shutil
import sys
import urllib.request
import zipfile

VERSION = "1.32.0"
PACKAGE = f"https://api.nuget.org/v3-flatcontainer/microsoft.ml.onnxruntime/{VERSION}/microsoft.ml.onnxruntime.{VERSION}.nupkg"
CATALOG = f"https://api.nuget.org/v3/registration5-gz-semver2/microsoft.ml.onnxruntime/{VERSION}.json"
# the catalog's hash on 25.11.2026, checked again against the catalog at every download
SHA512 = "fj2P9s5o2s5MvwwdDiCF4frwXUJed1gLh1wb0igCUnonbrvfoHMmAFtaj9atgYbBflcQtE3FQ6zGv/s75FQEsQ=="
IOS_INNER = "runtimes/ios/native/onnxruntime.xcframework.zip"
MAC_DYLIB = "runtimes/osx-arm64/native/libonnxruntime.dylib"
MAC_HEADERS = "build/native/include/"
MAC_NAME = "libonnxruntime.1.dylib"   # its install name @rpath/libonnxruntime.1.dylib: the app embeds it by this name


def get(url):
    request = urllib.request.Request(url, headers={"User-Agent": "onnxruntime-fetch"})
    with urllib.request.urlopen(request, timeout=600) as answer:
        return answer.read()


def package():
    """The NuGet package, checked by the catalog's SHA-512 and the one kept here."""
    entry = json.loads(gzip.decompress(get(CATALOG)))
    catalog = json.loads(get(entry["catalogEntry"]))
    if catalog["packageHash"] != SHA512 or catalog["packageHashAlgorithm"] != "SHA512":
        sys.exit("the catalog's hash changed: check the package before using it")
    data = get(PACKAGE)
    if base64.b64encode(hashlib.sha512(data).digest()).decode() != SHA512:
        sys.exit("the package does not match its hash")
    return data


def mac(out):
    """lib/libonnxruntime.1.dylib and include/*.h into out."""
    if (out / "lib" / MAC_NAME).exists() and (out / "include" / "onnxruntime_c_api.h").exists():
        print(f"{out} is there")
        return 0
    archive = zipfile.ZipFile(io.BytesIO(package()))
    if out.exists():
        shutil.rmtree(out)
    (out / "lib").mkdir(parents=True)
    (out / "include").mkdir()
    (out / "lib" / MAC_NAME).write_bytes(archive.read(MAC_DYLIB))
    for name in archive.namelist():
        if name.startswith(MAC_HEADERS) and name.endswith(".h") and "/" not in name[len(MAC_HEADERS):]:
            (out / "include" / name[len(MAC_HEADERS):]).write_bytes(archive.read(name))
    print(f"ONNX Runtime {VERSION} (osx-arm64) -> {out}")
    return 0


def ios(out):
    """onnxruntime.xcframework into out."""
    target = out / "onnxruntime.xcframework"
    if (target / "Info.plist").exists():
        print(f"{target} is there")
        return 0
    inner = zipfile.ZipFile(io.BytesIO(package())).read(IOS_INNER)
    out.mkdir(parents=True, exist_ok=True)
    if target.exists():
        shutil.rmtree(target)
    zipfile.ZipFile(io.BytesIO(inner)).extractall(out)
    print(f"ONNX Runtime {VERSION} -> {target}")
    return 0


def main():
    args = sys.argv[1:]
    if len(args) != 2 or args[0] not in ("--mac", "--ios"):
        sys.exit(__doc__)
    out = Path(args[1]).expanduser().resolve()
    return mac(out) if args[0] == "--mac" else ios(out)


if __name__ == "__main__":
    sys.exit(main())
