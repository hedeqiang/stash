# Optional maintenance dependency: gem install xcodeproj -v 1.27.0
# Run after adding or removing app Swift files. The checked-in Xcode project
# has no package dependencies and the release build uses SwiftPM directly.
require 'xcodeproj'
Dir.chdir(File.expand_path('..', __dir__))
project = Xcodeproj::Project.new('Stash.xcodeproj')
project.root_object.attributes['LastSwiftUpdateCheck'] = '1600'
project.build_configurations.each do |config|
  config.build_settings['MACOSX_DEPLOYMENT_TARGET'] = '15.0'
  config.build_settings['SWIFT_VERSION'] = '5.0'
  config.build_settings['ENABLE_USER_SCRIPT_SANDBOXING'] = 'YES'
  config.build_settings['SWIFT_OPTIMIZATION_LEVEL'] = config.name == 'Debug' ? '-Onone' : '-O'
end
sources = project.new_group('Sources', 'Sources')
targets = Dir['Sources/*'].sort.map do |path|
  name = File.basename(path)
  group = sources.new_group(name, name)
  type = name == 'Stash' ? :application : :static_library
  target = project.new_target(type, name, :osx, '15.0')
  files = Dir["#{path}/*.swift"].sort.map { |file| group.new_file(File.basename(file)) }
  target.add_file_references(files)
  target.build_configurations.each do |config|
    settings = config.build_settings
    settings['PRODUCT_NAME'] = '$(TARGET_NAME)'
    settings['PRODUCT_MODULE_NAME'] = name
    settings['SWIFT_VERSION'] = '5.0'
    settings['DEFINES_MODULE'] = 'YES' if type == :static_library
    settings['SKIP_INSTALL'] = 'YES' if type == :static_library
    settings['CODE_SIGN_IDENTITY'] = '-'
  end
  target
end
# Dependency proxies capture their target's current UUID. Seed stable IDs before linking libraries.
project.predictabilize_uuids
ui = targets.find { |t| t.name == 'StashUI' }
targets.each do |target|
  target.add_dependency(ui) if %w[StashCapture StashEditor StashTranslation StashShare StashSync].include?(target.name)
end
app = targets.find { |t| t.name == 'Stash' }
(targets - [app]).each do |lib|
  app.add_dependency(lib)
  app.frameworks_build_phase.add_file_reference(lib.product_reference)
end
app.build_configurations.each do |config|
  settings = config.build_settings
  settings['PRODUCT_BUNDLE_IDENTIFIER'] = 'com.hedeqiang.stash'
  settings['INFOPLIST_FILE'] = 'Resources/Info.plist'
  settings['LD_RUNPATH_SEARCH_PATHS'] = ['$(inherited)', '@executable_path/../Frameworks']
end
assets = project.new_group('Resources', 'Resources')
assets.new_file('Info.plist')
%w[Stash.icns StashBadge.pdf StashStatusTemplate.pdf].each do |name|
  app.resources_build_phase.add_file_reference(assets.new_file(name))
end
icons = assets.new_file('ServiceIcons')
icons.last_known_file_type = 'folder'
app.resources_build_phase.add_file_reference(icons)
app.resources_build_phase.add_file_reference(project.new_file('LICENSE'))
# Localized permission prompts for the keys in Info.plist.
strings = assets.new_variant_group('InfoPlist.strings')
%w[en zh-Hans].each do |language|
  strings.new_file("#{language}.lproj/InfoPlist.strings").name = language
end
app.resources_build_phase.add_file_reference(strings)
project.root_object.known_regions |= %w[en zh-Hans]
project.new_file('Package.swift')
project.new_file('README.md')
project.files.select { |file| file.path.end_with?('.framework') }.each do |framework|
  framework.path = "System/Library/Frameworks/#{File.basename(framework.path)}"
  framework.source_tree = 'SDKROOT'
end
project.predictabilize_uuids
project.save
scheme = Xcodeproj::XCScheme.new
scheme.configure_with_targets(app, nil, launch_target: true)
scheme.save_as(project.path, 'Stash', true)
