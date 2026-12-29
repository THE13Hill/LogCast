#!/bin/sh
#
#  publish-legacy.sh
#  LogCast
#
#  Purpose: publishes the .NET 6 legacy build as a self-contained package for Windows 7
#  x64 and x86.
#
#  Copyright (c) 2024 Rain Tan - see LICENSE for the MIT terms.
#  SPDX-License-Identifier: MIT
#

set -eu
cd "$(dirname "$0")/.."
runtime="${1:-win-x64}"
case "$runtime" in win-x64|win-x86) ;; *) printf '%s\n' 'Use win-x64 or win-x86' >&2; exit 2 ;; esac
output="artifacts/win7-${runtime#win-}"
"${DOTNET:-dotnet}" publish src/CastLogger.Windows/CastLogger.Windows.Legacy.csproj \
  -c Release -r "$runtime" --self-contained true \
  -p:PublishSingleFile=true -p:IncludeNativeLibrariesForSelfExtract=true \
  -p:EnableCompressionInSingleFile=true -o "$output"
cp tools/Start-Legacy-With-Trace.cmd "$output/"
