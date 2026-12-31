Pod::Spec.new do |s|
  s.name             = 'panorama_camera'
  s.version          = '0.1.0'
  s.summary          = 'Capture wide panorama photos with a guided native camera screen.'
  s.description      = <<-DESC
Capture wide panorama photos with a guided native camera screen. The image is stitched in real time while the user sweeps.
                       DESC
  s.homepage         = 'https://pub.dev/packages/panorama_camera'
  s.license          = { :file => '../LICENSE' }
  s.author           = 'The panorama_camera authors'
  s.source           = { :path => '.' }
  s.source_files        = 'panorama_camera/Sources/**/*.{h,c,swift}'
  s.public_header_files = 'panorama_camera/Sources/pano_core/include/*.h'
  s.dependency 'Flutter'
  s.platform = :ios, '13.0'

  # Flutter.framework does not contain a i386 slice.
  s.pod_target_xcconfig = { 'DEFINES_MODULE' => 'YES', 'EXCLUDED_ARCHS[sdk=iphonesimulator*]' => 'i386' }
  s.swift_version = '5.0'
end
