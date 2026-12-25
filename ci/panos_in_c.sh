#!/bin/sh
# Builds Panos in C, as a program that takes commands: panos_in_c.sh SOURCE OUTPUT
# SOURCE is https://github.com/drdpj/panos. This is the part of its build.sh that makes run_tool.
set -e
source=$1
output=$2
folder=$(mktemp -d)
files=$(ls "$source"/tests/*.c "$source"/panos/*.c "$source"/cpu/*.c "$source"/programs/*.c "$source"/io/*.c \
    "$source"/system/*.c "$source"/disc/*.c "$source"/native/*.c \
    | grep -v -e /tests/host.c -e /system/compiler.c -e /native/arm_ -e /native/a64_ -e /native/x86_start)
# Its compile.py gives some procedures other names, which the stand-ins in tests/ need
python3 "$source/compile.py" "$folder" "-std=c11 -O2" $files "$source/tests/disc/image.c" \
    "$source/tests/programs/run_tool.c" "$source/tests/programs/no_native.c"
gcc -o "$output" "$folder"/*.o
rm -r "$folder"
