#!/usr/bin/env python3
#
#  generate_vectors.py
#  LogCast
#
#  Purpose: turn the language-neutral conformance vectors in spec/vectors.json into the
#  flat, pipe-separated text the C test reads, so one JSON file stays the single source
#  and no JSON parser has to exist in C.
#
#  Copyright (c) 2024 Rain Tan - see LICENSE for the MIT terms.
#  SPDX-License-Identifier: MIT
#

import json
import sys

def hex_of(text):
    return text.encode("utf-8").hex()

def main():
    if len(sys.argv) != 3:
        sys.stderr.write("usage: generate_vectors.py <vectors.json> <out.txt>\n")
        return 2
    with open(sys.argv[1], encoding="utf-8") as handle:
        spec = json.load(handle)
    lines = ["# generated from spec/vectors.json - do not edit"]

    for vector in spec["transform"]["vectors"]:
        lines.append("T|{}|{}|{}|{}".format(
            vector["name"], hex_of(vector["plain"]), hex_of(vector["key"]), vector["cipherHex"]))

    wrap = spec["transform"]["wrap"]
    pattern = wrap["keyPattern"]
    key_chars = "".join(chr(pattern["first"] + (i * pattern["step"]) % pattern["modulus"])
                        for i in range(pattern["count"]))
    lines.append("W|{}|{}|{}|{}|{}".format(
        wrap["name"], wrap["length"], key_chars.encode("utf-8").hex(),
        wrap["cipherHex"], wrap["cipherSha256"]))

    for frame in spec["frames"]:
        key = frame.get("key")
        lines.append("F|{}|{}|{}|{}|{}|{}".format(
            frame["name"], hex_of(frame["message"]), hex_of(frame["sourceId"]),
            "-" if key is None else hex_of(key), frame["maxPayload"], ";".join(frame["frames"])))

    for case in spec.get("structural", []):
        repeat = case["messageRepeat"]
        key = case.get("key")
        lengths = ",".join(str(value) for value in case["payloadLengths"])
        flags = ",".join(str(value) for value in case["flags"])
        indexes = ",".join(str(value) for value in case["indexes"])
        lines.append("S|{}|{}|{}|{}|{}|{}|{}|{}|{}|{}".format(
            case["name"], repeat["count"], repeat["byte"], hex_of(case["sourceId"]),
            "-" if key is None else hex_of(key), case["maxPayload"],
            case["frameCount"], lengths, flags, indexes))

    for case in spec.get("invalid", []):
        repeat = case.get("messageRepeat")
        count = 0 if repeat is None else repeat["count"]
        byte = "00" if repeat is None else repeat["byte"]
        lines.append("I|{}|{}|{}|{}|{}|{}".format(
            case["name"], hex_of(case["sourceId"]), byte, count, case["maxPayload"], case["status"]))

    with open(sys.argv[2], "w", encoding="utf-8") as handle:
        handle.write("\n".join(lines) + "\n")
    print("wrote {} lines to {}".format(len(lines), sys.argv[2]))
    return 0


if __name__ == "__main__":
    sys.exit(main())
