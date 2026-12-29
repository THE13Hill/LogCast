#!/bin/sh
#
#  publish.sh
#  LogCast
#
#  Purpose: publishes the .NET 8 build as a self-contained win-x64 executable.
#
#  Copyright (c) 2024 Rain Tan - see LICENSE for the MIT terms.
#  SPDX-License-Identifier: MIT
#

set -eu
cd "$(dirname "$0")/.."
runtime="${1:-win-x64}"
case "$runtime" in win-x64|win-arm64) ;; *) printf '%s\n' 'Use win-x64 or win-arm64' >&2; exit 2 ;; esac
"${DOTNET:-dotnet}" publish src/CastLogger.Windows/CastLogger.Windows.csproj \
  -c Release -r "$runtime" --self-contained true \
  -p:PublishSingleFile=true -p:IncludeNativeLibrariesForSelfExtract=true \
  -p:EnableCompressionInSingleFile=true -o "artifacts/$runtime"
