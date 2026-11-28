//
//  StreamManager.h
//  Moonlight
//
//  Created by Diego Waxemberg on 10/20/14.
//  Copyright (c) 2014 Moonlight Stream. All rights reserved.
//

#import "StreamConfiguration.h"
#import "Connection.h"

NS_ASSUME_NONNULL_BEGIN

@interface StreamManager : NSOperation

/// Optional decoded-frame output for clients that render Moonlight frames outside
/// the legacy StreamView. Set before adding this operation to an operation queue.
@property (nonatomic, copy, nullable) MoonlightDecodedFrameHandler decodedFrameHandler;

- (id) initWithConfig:(StreamConfiguration*)config renderView:(UIView*)view connectionCallbacks:(id<ConnectionCallbacks>)callback;

- (void) stopStream;

- (NSString*) getStatsOverlayText;

@end

NS_ASSUME_NONNULL_END
