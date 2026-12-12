//
//  ArrowBarButton.m
//  iSH
//
//  Created by Theodore Dubois on 9/23/18.
//

#import "ArrowBarButton.h"


@interface ArrowBarButton ()
@property UIImageView *symbol;
@property CGPoint startPoint;
@property (nonatomic) ArrowDirection direction;
@property BOOL accessibilityUpDown;
@property NSTimer *timer;

@end

@implementation ArrowBarButton

- (instancetype)initWithFrame:(CGRect)frame {
    if (self = [super initWithFrame:frame]) {
        [self setup];
    }
    return self;
}
- (instancetype)initWithCoder:(NSCoder *)aDecoder {
    if (self = [super initWithCoder:aDecoder]) {
        [self setup];
    }
    return self;
}

- (void)setup {
    self.symbol = [[UIImageView alloc] initWithImage:[UIImage systemImageNamed:@"arrow.up.and.down.and.arrow.left.and.right"]];
    self.symbol.contentMode = UIViewContentModeCenter;
    self.symbol.frame = self.bounds;
    self.symbol.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
    [self addSubview:self.symbol];
    self.accessibilityUpDown = YES;
}

- (BOOL)isAccessibilityElement {
    return YES;
}
- (UIAccessibilityTraits)accessibilityTraits {
    return UIAccessibilityTraitAdjustable;
}
- (NSString *)accessibilityLabel {
    return self.accessibilityUpDown ? @"Arrow Keys Up or Down" : @"Arrow Keys Left or Right";
}
- (NSString *)accessibilityHint {
    return @"Double tap to toggle direction";
}

- (BOOL)accessibilityActivate {
    self.accessibilityUpDown = !self.accessibilityUpDown;
    return TRUE;
}

- (void)accessibilityIncrement {
    if (self.accessibilityUpDown)
        self.direction = ArrowUp;
    else
        self.direction = ArrowLeft; // this might be wrong in RTL
    self.direction = ArrowNone;
}
- (void)accessibilityDecrement {
    if (self.accessibilityUpDown)
        self.direction = ArrowDown;
    else
        self.direction = ArrowRight;
    self.direction = ArrowNone;
}

- (void)awakeFromNib {
    [super awakeFromNib];
    self.backgroundColor = UIColor.clearColor;
}

- (BOOL)beginTrackingWithTouch:(UITouch *)touch withEvent:(UIEvent *)event {
    [super beginTrackingWithTouch:touch withEvent:event];
    self.startPoint = [touch locationInView:self];
    self.selected = YES;
    return YES;
}

- (BOOL)continueTrackingWithTouch:(UITouch *)touch withEvent:(UIEvent *)event {
    [super continueTrackingWithTouch:touch withEvent:event];
    CGPoint currentPoint = [touch locationInView:self];
    CGPoint diff = CGPointMake(currentPoint.x - self.startPoint.x, currentPoint.y - self.startPoint.y);
    if (hypot(diff.x, diff.y) < 20) {
        self.direction = ArrowNone;
    } else if (fabs(diff.x) > fabs(diff.y)) {
        // more to the side
        if (diff.x > 0)
            self.direction = ArrowRight;
        else
            self.direction = ArrowLeft;
    } else {
        // more up and down
        if (diff.y > 0)
            self.direction = ArrowDown;
        else
            self.direction = ArrowUp;
    }
    return YES;
}

- (void)endTrackingWithTouch:(UITouch *)touch withEvent:(UIEvent *)event {
    [super endTrackingWithTouch:touch withEvent:event];
    self.selected = NO;
    self.direction = ArrowNone;
}
- (void)cancelTrackingWithEvent:(UIEvent *)event {
    [super cancelTrackingWithEvent:event];
    self.selected = NO;
    self.direction = ArrowNone;
}

- (void)setDirection:(ArrowDirection)direction {
    ArrowDirection oldDirection = _direction;
    _direction = direction;
    if (direction != oldDirection) {
        NSArray *symbols = @[@"arrow.up.and.down.and.arrow.left.and.right", @"arrow.up", @"arrow.down", @"arrow.left", @"arrow.right"];
        self.symbol.image = [UIImage systemImageNamed:symbols[direction]];
        [self.timer invalidate];
        if (direction != ArrowNone) {
            [self sendActionsForControlEvents:UIControlEventValueChanged];
            self.timer = [NSTimer scheduledTimerWithTimeInterval:0.5 repeats:NO block:^(NSTimer *timer) {
                [self sendActionsForControlEvents:UIControlEventValueChanged];
                self.timer = [NSTimer scheduledTimerWithTimeInterval:0.1 repeats:YES block:^(NSTimer *timer) {
                    [self sendActionsForControlEvents:UIControlEventValueChanged];
                }];
            }];
        }
    }
}

- (void)setSelected:(BOOL)selected {
    [super setSelected:selected];
    self.symbol.alpha = selected ? 0.6 : 1;
}

- (void)setKeyAppearance:(UIKeyboardAppearance)keyAppearance {
    _keyAppearance = keyAppearance;
    self.tintColor = keyAppearance == UIKeyboardAppearanceLight ? UIColor.blackColor : UIColor.whiteColor;
}

@end
