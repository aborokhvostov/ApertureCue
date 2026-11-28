# Importing depth images on macOS

Choose **Devices → Import depth image…** to open a HEIF or JPEG photo
containing an auxiliary depth or disparity map. Save the derived PNG and
ApertureCue assigns it to the selected surface through the normal media
importer. With no selected surface, the importer creates one. The project
references the PNG as an ordinary image. Keep the PNG with the project or
use Collect.

The importer reads the primary image’s auxiliary map and applies its EXIF
orientation. It maps the finite positive range in each image to 8-bit
grayscale. Nearer values appear brighter for both depth and disparity.
Invalid samples are black. A constant valid map appears mid gray. A
color-only image or a map with no valid samples returns an error. The
input is limited to 256 MiB and the map to 4096 pixels on each edge.
The generated PNG is visualization artwork. The original photo preserves
its depth measurements and any calibration metadata.

## Verification and live-device scope

`ApertureCue --depth-image-test` generates original HEIF and JPEG fixtures
with embedded depth and disparity, checks the derived PNG and uses the
ordinary Metal projection surface for the final pixel comparison. The
report is under `artifacts/local/depth-image/report.json`.

ImageIO exposes auxiliary depth and disparity in still files, and
AVDepthData supports reading them in native macOS. Xcode’s public macOS
SDK marks `AVCaptureDepthDataOutput`, `activeDepthDataFormat` and
`supportedDepthDataFormats` unavailable for native macOS capture. Live
depth providers such as RealSense and Kinect need their own device SDK
and equipment checks. [Apple AVDepthData](https://developer.apple.com/documentation/avfoundation/avdepthdata)
· [Apple AVCaptureDepthDataOutput](https://developer.apple.com/documentation/avfoundation/avcapturedepthdataoutput)
· [RealSense macOS scope](https://github.com/realsenseai/librealsense/blob/master/doc/installation_osx.md)
