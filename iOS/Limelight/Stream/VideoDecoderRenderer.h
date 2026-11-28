//
//  VideoDecoderRenderer.h
//  Moonlight
//
//  Created by Cameron Gutman on 10/18/14.
//  Copyright (c) 2014 Moonlight Stream. All rights reserved.
//

@import AVFoundation;
@import CoreVideo;
@import CoreMedia;

NS_ASSUME_NONNULL_BEGIN

typedef void (^MoonlightDecodedFrameHandler)(CVPixelBufferRef pixelBuffer, CMTime presentationTime);

#import "ConnectionCallbacks.h"

#include "Limelight.h"

@interface VideoDecoderRenderer : NSObject

/// Optional decoded-frame tap for external Metal renderers. The callback receives
/// a retained pixel buffer valid for the duration of the callback.
@property (nonatomic, copy, nullable) MoonlightDecodedFrameHandler decodedFrameHandler;

- (id)initWithView:(UIView*)view callbacks:(id<ConnectionCallbacks>)callbacks streamAspectRatio:(float)aspectRatio useFramePacing:(BOOL)useFramePacing;

- (void)setupWithVideoFormat:(int)videoFormat width:(int)videoWidth height:(int)videoHeight frameRate:(int)frameRate;
- (void)start;
- (void)stop;
- (void)setHdrMode:(BOOL)enabled;

- (int)submitDecodeBuffer:(unsigned char *)data length:(int)length bufferType:(int)bufferType decodeUnit:(PDECODE_UNIT)du;

@end

NS_ASSUME_NONNULL_END
