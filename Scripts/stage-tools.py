#!/usr/bin/env python3
import os
import shutil
import subprocess
import sys
import tarfile
from pathlib import Path, PurePosixPath

archives, contents = map(Path, sys.argv[1:])
helpers = contents / "Helpers"
frameworks = contents / "Frameworks"
licenses = contents / "Resources" / "Third-Party Licenses"
for directory in (helpers, frameworks, licenses):
    directory.mkdir(parents=True, exist_ok=True)

usb_tools = {"idevice_id", "ideviceinfo", "ideviceinstaller"}
candidates = {}


def command(*args):
    return subprocess.check_output(args, text=True, stderr=subprocess.STDOUT)


def copy_member(archive, member, output):
    with archive.extractfile(member) as source, output.open("wb") as destination:
        shutil.copyfileobj(source, destination)
    output.chmod(0o755)


for archive_path in sorted(archives.glob("*.tar.gz")):
    formula = archive_path.name.removesuffix(".tar.gz")
    with tarfile.open(archive_path) as archive:
        for member in archive.getmembers():
            path = PurePosixPath(member.name)
            if member.isfile() and path.parent.name == "bin" and path.name in usb_tools:
                copy_member(archive, member, helpers / path.name)
            elif formula == "ipatool" and member.isfile() and path.name.startswith("ipatool-"):
                copy_member(archive, member, helpers / "ipatool")
            elif path.parent.name == "lib" and path.suffix == ".dylib" and (member.isfile() or member.issym()):
                candidates[(formula, path.name)] = (archive_path, member.name, member.linkname)
            elif member.isfile() and len(path.parts) == 3 and path.name.startswith(("COPYING", "LICENSE", "NOTICE")):
                license_folder = licenses / formula
                license_folder.mkdir(exist_ok=True)
                (license_folder / path.name).write_bytes(archive.extractfile(member).read())

shutil.copyfile(archives / "ipatool.LICENSE", licenses / "ipatool-LICENSE")


def materialize(formula, name):
    while True:
        archive_path, member, link = candidates[(formula, name)]
        if not link:
            break
        name = PurePosixPath(link).name
    output = frameworks / name
    if not output.exists():
        with tarfile.open(archive_path) as archive:
            copy_member(archive, archive.getmember(member), output)
        rewrite_dependencies(output)
    return name


def rewrite_dependencies(binary):
    output = command("/usr/bin/otool", "-L", str(binary))
    dependencies = [line.strip().split(" (compatibility", 1)[0] for line in output.splitlines()[1:]]
    options = []
    if binary.suffix == ".dylib":
        options += ["-id", "@loader_path/" + binary.name]
        dependencies = dependencies[1:]
    for dependency in dependencies:
        if dependency.startswith(("/usr/lib/", "/System/Library/")):
            continue
        path = PurePosixPath(dependency)
        name = path.name
        if path.parent.name != "lib":
            raise ValueError(f"Unknown dependency path: {dependency}")
        formula = path.parent.parent.name
        if (formula, name) not in candidates:
            (formula,) = {key[0] for key in candidates if key[1] == name}
        local_name = materialize(formula, name)
        local_path = local_name if binary.parent == frameworks else "../Frameworks/" + local_name
        options += ["-change", dependency, "@loader_path/" + local_path]
    if options:
        subprocess.run(["/usr/bin/install_name_tool", *options, str(binary)], check=True)
    subprocess.run(["/usr/bin/codesign", "--force", "--sign", "-", str(binary)], check=True)


for tool in sorted(usb_tools):
    rewrite_dependencies(helpers / tool)
