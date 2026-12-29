#!/usr/bin/env ruby
#
#  generate_xcode_project.rb
#  LogCast
#
#  Purpose: regenerates the framework-only Xcode project from the source layout; refuses
#  to overwrite an existing project unless --overwrite is passed.
#
#  Copyright (c) 2024 Rain Tan - see LICENSE for the MIT terms.
#  SPDX-License-Identifier: MIT
#

require "fileutils"
require "xcodeproj"

root = File.expand_path("..", __dir__)
project_path = File.join(root, "LogCast.xcodeproj")

if File.exist?(project_path) && !ARGV.include?("--overwrite")
  abort "Refusing to replace #{project_path}. Re-run with --overwrite to regenerate it."
end

FileUtils.rm_rf(project_path)
project = Xcodeproj::Project.new(project_path)

sources_group = project.main_group.new_group("Sources", "Sources")
log_cast_group = sources_group.new_group("LogCast", "LogCast")
include_group = log_cast_group.new_group("include", "include")

implementation = log_cast_group.new_file("LCLogCast.m")
headers = %w[
  LogCast.h
  LCLogCastConfiguration.h
  LCLogCastPacketEncoder.h
  LCLogCaster.h
].map { |name| include_group.new_file(name) }

target = project.new_target(:framework, "LogCast", :ios, "13.0")
target.add_file_references([implementation])
headers.each do |header|
  build_file = target.headers_build_phase.add_file_reference(header, true)
  build_file.settings = { "ATTRIBUTES" => ["Public"] }
end

foundation = project.frameworks_group.new_file("System/Library/Frameworks/Foundation.framework")
target.frameworks_build_phase.add_file_reference(foundation, true)

target.build_configurations.each do |configuration|
  configuration.build_settings.merge!(
    "CLANG_ENABLE_MODULES" => "YES",
    "CODE_SIGNING_ALLOWED" => "NO",
    "CODE_SIGNING_REQUIRED" => "NO",
    "CURRENT_PROJECT_VERSION" => "1",
    "DEFINES_MODULE" => "YES",
    "GENERATE_INFOPLIST_FILE" => "YES",
    "HEADER_SEARCH_PATHS" => "$(SRCROOT)/Sources/LogCast/include",
    "IPHONEOS_DEPLOYMENT_TARGET" => "13.0",
    "MARKETING_VERSION" => "1.0.0",
    "PRODUCT_BUNDLE_IDENTIFIER" => "com.example.LogCast",
    "PRODUCT_MODULE_NAME" => "$(TARGET_NAME)",
    "SKIP_INSTALL" => "NO"
  )
end

project.build_configurations.each do |configuration|
  configuration.build_settings["CLANG_ENABLE_MODULES"] = "YES"
  configuration.build_settings["IPHONEOS_DEPLOYMENT_TARGET"] = "13.0"
end

project.save

scheme = Xcodeproj::XCScheme.new
scheme.add_build_target(target)
scheme.save_as(project_path, "LogCast", true)
