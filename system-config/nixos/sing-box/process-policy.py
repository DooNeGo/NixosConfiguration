"""Install the router's process policy on a cgroup."""

import argparse
import json
import struct
import subprocess
import sys
from pathlib import Path

HOOKS = {
    "sock_create": "socket_created",
    "connect4": "connect4",
    "connect6": "connect6",
    "sendmsg4": "sendmsg4",
    "sendmsg6": "sendmsg6",
}
PROGRAMS = {program: hook for hook, program in HOOKS.items()}


def hex_bytes(value):
    return value.hex(" ").split()


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--bpftool", required=True)
    parser.add_argument("--cgroup", type=Path, required=True)
    parser.add_argument("--pin-directory", type=Path, required=True)
    parser.add_argument("--object", type=Path)
    parser.add_argument("--rules", type=Path)
    parser.add_argument("action", choices=("start", "stop"))
    args = parser.parse_args()
    if args.action == "start" and (args.object is None or args.rules is None):
        parser.error("start requires --object and --rules")

    directory = args.pin_directory
    programs = directory / "programs"
    maps = directory / "maps"
    task_policies = directory.with_name(f"{directory.name}-task-policies")

    def run(*command):
        subprocess.run([args.bpftool, *command], check=True)

    def detach():
        # By program id, not by pin: a hook outlives its pin, and the next start would stack a second set.
        shown = subprocess.run(
            [args.bpftool, "-j", "cgroup", "show", args.cgroup], capture_output=True, text=True, check=True
        ).stdout
        errors = []
        for entry in json.loads(shown):
            if entry["name"] in PROGRAMS:
                try:
                    run("cgroup", "detach", args.cgroup, PROGRAMS[entry["name"]], "id", str(entry["id"]))
                except subprocess.CalledProcessError as error:
                    errors.append(error)
        if errors:
            raise RuntimeError("some process policy hooks could not be detached") from errors[0]

    def unpin():
        for subdirectory in (programs, maps):
            if subdirectory.is_dir():
                for entry in subdirectory.iterdir():
                    entry.unlink()
                subdirectory.rmdir()
        directory.rmdir()

    def reset():
        try:
            detach()
        finally:
            if directory.exists():
                unpin()

    def clean():
        try:
            reset()
        except (RuntimeError, subprocess.CalledProcessError) as error:
            print(f"process-policy: {error}", file=sys.stderr)

    if args.action == "stop":
        reset()
        return

    rules = json.loads(args.rules.read_text(encoding="utf-8"))

    reset()  # a start that died halfway leaves pins and maybe hooks; stacking a second set is worse than failing
    directory.mkdir()
    try:
        programs.mkdir()
        maps.mkdir()
        reuse = ["map", "name", "policies", "pinned", task_policies] if task_policies.exists() else []
        run("prog", "loadall", args.object, programs, *reuse, "pinmaps", maps, "autoattach")
        for name, mark in rules.items():
            run(
                "map",
                "update",
                "pinned",
                maps / "executable_marks",
                "key",
                "hex",
                *hex_bytes(name.encode().ljust(256, b"\0")),
                "value",
                "hex",
                *hex_bytes(struct.pack("=i", mark)),
            )
        for hook, program in HOOKS.items():
            run(
                "cgroup",
                "attach",
                args.cgroup,
                hook,
                "pinned",
                programs / program,
                "multi",
            )
        if not reuse:
            run("map", "pin", "pinned", maps / "policies", task_policies)
    except Exception:
        clean()
        raise


if __name__ == "__main__":
    main()
