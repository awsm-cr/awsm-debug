#!/usr/bin/env python3
"""Compares source locations found by awsm-debug with those of other tools.

  compare.py LOCATE MODULE...

LOCATE is built from locate.cr. For addresses all over the code section of each
module, files, lines, columns and the nesting of inlined functions have to equal
what `wasm-tools addr2line` says, and function names what `llvm-symbolizer` says.
The tools may be given as WASM_TOOLS and LLVM_SYMBOLIZER (23 or newer).
"""
import json, os, re, subprocess, sys

WASM_TOOLS = os.environ.get("WASM_TOOLS", "wasm-tools")
SYMBOLIZER = os.environ.get("LLVM_SYMBOLIZER", "llvm-symbolizer")
MAX_ADDRESSES = 6000
# Versions 18 and 20 of llvm-symbolizer give lines and names of different places
# for one address in a module, so they can't be the reference.
MIN_LLVM = 23


def run(*command, stdin=None):
    return subprocess.run(command, input=stdin, capture_output=True, text=True, check=True, timeout=120).stdout


def code_section(module):
    for line in run(WASM_TOOLS, "objdump", module).splitlines():
        if match := re.match(r"\s*code\s*\|\s*0x([0-9a-f]+) -\s*0x([0-9a-f]+)", line):
            return int(match[1], 16), int(match[2], 16)
    sys.exit(f"{module} has no code")


def with_wasm_tools(module, addresses):
    """Returns (file, line, column) of every frame by address."""
    result = {}
    for start in range(0, len(addresses), 1000):
        for line in run(WASM_TOOLS, "addr2line", module, *addresses[start:start + 1000]).splitlines():
            if match := re.match(r"(0x[0-9a-f]+): (.*)", line):
                frames = result[match[1]] = []
                line = match[2]
            if line.startswith("no dwarf frames"): continue
            place = re.search(r" (\S*/\S*?)(?::(\d+))?(?::(\d+))?$", line)
            frames.append((place[1], int(place[2] or 0), int(place[3] or 0)) if place else ("", 0, 0))
    return result


def with_llvm(module, addresses):
    """Returns the function names of every frame by address."""
    output = run(SYMBOLIZER, f"--obj={module}", "--no-demangle", "--output-style=JSON", stdin="\n".join(addresses) + "\n")
    return {item["Address"]: [symbol["FunctionName"] for symbol in item.get("Symbol", [])] for item in map(json.loads, output.splitlines())}


def with_awsm(locate, module, addresses):
    places, names = {address: [] for address in addresses}, {address: [] for address in addresses}
    for line in run(locate, module, stdin="\n".join(addresses) + "\n").splitlines():
        address, name, file, row, column, located = line.split("\t")
        names[address].append(name)
        if located: places[address].append((file, int(row or 0), int(column or 0)))
    return places, names


def main():
    if int(re.search(r"version (\d+)", run(SYMBOLIZER, "--version"))[1]) < MIN_LLVM:
        sys.exit(f"llvm-symbolizer {MIN_LLVM} or newer is needed")
    failed = False
    for module in sys.argv[2:]:
        start, end = code_section(module)
        step = max(1, (end - start) // MAX_ADDRESSES) | 1  # Odd, not to favour an alignment.
        addresses = [hex(address) for address in range(start, end, step)]
        places, names = with_awsm(sys.argv[1], module, addresses)
        expected_places, expected_names = with_wasm_tools(module, addresses), with_llvm(module, addresses)
        wrong_places = [a for a in addresses if places[a] != expected_places[a]]
        # Both name the functions of the module alike, but llvm-symbolizer has none for the few
        # addresses that belong to no instruction.
        named = [a for a in addresses if places[a]]
        wrong_names = [a for a in named if names[a] != expected_names[a]]
        located = sum(bool(places[a]) for a in addresses)
        print(f"{os.path.basename(module):28} {len(addresses)} addresses, {located} located, {sum(len(p) > 1 for p in places.values())} inlined, "
              f"{len(wrong_places)} wrong places, {len(wrong_names)}/{len(named)} wrong names")
        for a in wrong_places[:3]: print("  place", a, places[a], "expected", expected_places[a])
        for a in wrong_names[:3]: print("  name", a, names[a], "expected", expected_names[a])
        failed |= bool(wrong_places or wrong_names) or located == 0
    return failed


if __name__ == "__main__":
    sys.exit(main())
