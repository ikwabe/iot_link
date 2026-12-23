#
# CocoaPods spec for apps that don't use Swift Package Manager.
# Keep it in step with iot_link/Package.swift.
#
Pod::Spec.new do |s|
  s.name             = 'iot_link'
  s.version          = '0.2.0'
  s.summary          = 'Connect Flutter apps to IoT devices over Wi-Fi and Bluetooth Low Energy.'
  s.description      = <<-DESC
Join an IoT device's own Wi-Fi hotspot and talk to it over local HTTP, or scan
for, connect to and exchange data with Bluetooth Low Energy devices.
                       DESC
  s.homepage         = 'https://pub.dev/packages/iot_link'
  s.license          = { :file => '../LICENSE' }
  s.authors          = 'iot_link authors'
  s.source           = { :path => '.' }
  s.source_files     = 'iot_link/Sources/iot_link/**/*.swift'
  s.resource_bundles = { 'iot_link_privacy' => ['iot_link/Sources/iot_link/PrivacyInfo.xcprivacy'] }
  s.dependency 'Flutter'
  s.platform = :ios, '15.0'
  s.frameworks = 'CoreBluetooth', 'CoreLocation', 'Network', 'NetworkExtension'

  # Flutter.framework does not contain a i386 slice.
  s.pod_target_xcconfig = { 'DEFINES_MODULE' => 'YES', 'EXCLUDED_ARCHS[sdk=iphonesimulator*]' => 'i386' }
  s.swift_version = '5.0'
end
