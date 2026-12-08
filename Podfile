platform :ios, '16.0'
project 'SMBPlayer.xcodeproj'

target 'SMBPlayer' do
  use_frameworks!
  pod 'MobileVLCKit', '3.6.0'

  target 'SMBPlayerTests' do
    inherit! :search_paths
  end
end

post_install do |installer|
  installer.pods_project.targets.each do |target|
    target.build_configurations.each do |config|
      config.build_settings['IPHONEOS_DEPLOYMENT_TARGET'] = '12.0'
    end
  end
end
