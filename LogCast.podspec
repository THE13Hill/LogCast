//
//  LogCast.podspec
//  LogCast
//
//  Purpose: CocoaPods spec: points at the same sources under Caster/ at the version the
//  release tag carries.
//
//  Copyright (c) 2024 Rain Tan - see LICENSE for the MIT terms.
//  SPDX-License-Identifier: MIT
//

Pod::Spec.new do |spec|
  spec.name = "LogCast"
  spec.version = "1.0.0"
  spec.summary = "Outbound IPv4 UDP multicast log sender for iOS."
  spec.description = <<-DESC
    LogCast streams diagnostic logs from an iOS app as IPv4 UDP multicast
    datagrams. It is designed for watching real-device logs from a desktop when
    Bonjour discovery or a routable unicast peer is unavailable, including inside
    packet-tunnel and VPN sessions. Outbound only, no acknowledgement, no retry.
  DESC
  spec.homepage = "https://github.com/raintan/LogCast"
  spec.license = { :type => "MIT", :file => "LICENSE" }
  spec.author = { "Rain Tan" => "raintan@users.noreply.github.com" }
  spec.source = { :git => "https://github.com/raintan/LogCast.git", :tag => spec.version.to_s }
  spec.ios.deployment_target = "13.0"
  spec.osx.deployment_target = "13.0"
  spec.source_files = "Caster/Sources/LogCast/**/*.{h,m}"
  spec.public_header_files = "Caster/Sources/LogCast/include/**/*.h"
  spec.frameworks = "Foundation"
  spec.requires_arc = true
end
