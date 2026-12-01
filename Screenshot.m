#import "Screenshot.h"
#import <ImageIO/ImageIO.h>
#import <UniformTypeIdentifiers/UniformTypeIdentifiers.h>

static NSData *EncodeImage(CGImageRef image, UTType *type, NSDictionary *properties) {
    NSMutableData *bytes = [NSMutableData data];
    CGImageDestinationRef destination = CGImageDestinationCreateWithData(
        (__bridge CFMutableDataRef)bytes, (__bridge CFStringRef)type.identifier, 1, NULL);
    if (!destination) return nil;
    CGImageDestinationAddImage(destination, image, (__bridge CFDictionaryRef)properties);
    BOOL encoded = CGImageDestinationFinalize(destination);
    CFRelease(destination);
    return encoded ? bytes : nil;
}

NSString *ScreenshotDataURL(NSData *data) {
    if (!data.length || data.length > 40 * 1024 * 1024) return nil;
    CGImageSourceRef source = CGImageSourceCreateWithData((__bridge CFDataRef)data, NULL);
    if (!source) return nil;
    NSDictionary *options = @{
        (__bridge id)kCGImageSourceCreateThumbnailFromImageAlways: @YES,
        (__bridge id)kCGImageSourceCreateThumbnailWithTransform: @YES,
        (__bridge id)kCGImageSourceThumbnailMaxPixelSize: @2560
    };
    CGImageRef image = CGImageSourceCreateThumbnailAtIndex(source, 0, (__bridge CFDictionaryRef)options);
    CFRelease(source);
    if (!image) return nil;
    NSString *mime = @"image/png";
    NSData *bytes = EncodeImage(image, UTTypePNG, @{});
    if (!bytes || bytes.length > 4 * 1024 * 1024) {
        mime = @"image/jpeg";
        bytes = EncodeImage(image, UTTypeJPEG,
                            @{ (__bridge id)kCGImageDestinationLossyCompressionQuality: @0.91 });
    }
    CGImageRelease(image);
    if (!bytes.length || bytes.length > 4 * 1024 * 1024) return nil;
    return [NSString stringWithFormat:@"data:%@;base64,%@", mime, [bytes base64EncodedStringWithOptions:0]];
}
