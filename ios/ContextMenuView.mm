#import "ContextMenuView.h"

#import <react/renderer/components/ContextMenuViewSpec/ComponentDescriptors.h>
#import <react/renderer/components/ContextMenuViewSpec/EventEmitters.h>
#import <react/renderer/components/ContextMenuViewSpec/Props.h>
#import <react/renderer/components/ContextMenuViewSpec/RCTComponentViewHelpers.h>

#import "RCTFabricComponentsPlugins.h"

using namespace facebook::react;

@implementation ContextMenuView {
  UIView *_menuContainer;
  UIContextMenuInteraction *_interaction;
  std::vector<ContextMenuViewMenuItemsStruct> _menuItems;
}

+ (ComponentDescriptorProvider)componentDescriptorProvider
{
  return concreteComponentDescriptorProvider<ContextMenuViewComponentDescriptor>();
}

- (instancetype)initWithFrame:(CGRect)frame
{
  if (self = [super initWithFrame:frame]) {
    static const auto defaultProps = std::make_shared<const ContextMenuViewProps>();
    _props = defaultProps;

    // Host the trigger content + the UIContextMenuInteraction on an INNER view,
    // never on `self`. `self` is the view Fabric index-tracks inside the list
    // container; attaching the interaction to `self` makes iOS's context-menu
    // "lift" reparent `self` within that container, desyncing Fabric's child
    // indices -> "Attempt to unmount a view which has a different index" crash
    // on the next scroll-recycle. With the interaction on `_menuContainer`, the
    // lift reparents the inner view *inside* `self`, so `self`'s position in the
    // list container is never touched.
    _menuContainer = [[UIView alloc] initWithFrame:self.bounds];
    _menuContainer.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
    [self addSubview:_menuContainer];

    _interaction = [[UIContextMenuInteraction alloc] initWithDelegate:self];
    [_menuContainer addInteraction:_interaction];
  }
  return self;
}

- (void)updateProps:(Props::Shared const &)props oldProps:(Props::Shared const &)oldProps
{
  const auto &newProps = *std::static_pointer_cast<ContextMenuViewProps const>(props);
  _menuItems = newProps.menuItems;
  [super updateProps:props oldProps:oldProps];
}

#pragma mark - Child mounting

// Route Fabric children into the inner container so the context-menu lift
// (which targets `_menuContainer`) moves them as a unit inside `self`, and so
// `self` itself is never reparented within the list container — the cause of
// the "Attempt to unmount a view which has a different index" crash.
- (void)mountChildComponentView:(UIView<RCTComponentViewProtocol> *)childComponentView index:(NSInteger)index
{
  [_menuContainer insertSubview:childComponentView atIndex:index];
}

- (void)unmountChildComponentView:(UIView<RCTComponentViewProtocol> *)childComponentView index:(NSInteger)index
{
  [childComponentView removeFromSuperview];
}

- (void)prepareForRecycle
{
  [super prepareForRecycle];
  _menuItems.clear();
}

#pragma mark - UIContextMenuInteractionDelegate

- (UIContextMenuConfiguration *)contextMenuInteraction:(UIContextMenuInteraction *)interaction
                       configurationForMenuAtLocation:(CGPoint)location
{
  __weak ContextMenuView *weakSelf = self;
  std::vector<ContextMenuViewMenuItemsStruct> itemsCopy = _menuItems;

  return [UIContextMenuConfiguration configurationWithIdentifier:nil
                                                 previewProvider:nil
                                                  actionProvider:^UIMenu * _Nullable(NSArray<UIMenuElement *> * _Nonnull suggestedActions) {
    NSMutableArray<UIAction *> *actions = [NSMutableArray array];

    for (const auto &item : itemsCopy) {
      NSString *itemId = [NSString stringWithUTF8String:item.id.c_str()];
      NSString *title = [NSString stringWithUTF8String:item.title.c_str()];
      NSString *systemImageName = [NSString stringWithUTF8String:item.systemImage.c_str()];

      UIImage *image = systemImageName.length > 0
        ? [UIImage systemImageNamed:systemImageName]
        : nil;

      UIMenuElementAttributes attributes = 0;
      if (item.destructive) attributes |= UIMenuElementAttributesDestructive;
      if (item.disabled) attributes |= UIMenuElementAttributesDisabled;

      UIAction *action = [UIAction actionWithTitle:title
                                            image:image
                                       identifier:nil
                                          handler:^(__kindof UIAction * _Nonnull a) {
        ContextMenuView *strongSelf = weakSelf;
        if (!strongSelf) return;
        auto eventEmitter = std::dynamic_pointer_cast<const ContextMenuViewEventEmitter>(strongSelf->_eventEmitter);
        if (eventEmitter) {
          ContextMenuViewEventEmitter::OnMenuItemPress event;
          event.id = std::string([itemId UTF8String]);
          eventEmitter->onMenuItemPress(event);
        }
      }];
      action.attributes = attributes;
      [actions addObject:action];
    }

    return [UIMenu menuWithTitle:@"" children:actions];
  }];
}

- (void)contextMenuInteraction:(UIContextMenuInteraction *)interaction
       willDisplayMenuForConfiguration:(UIContextMenuConfiguration *)configuration
                         animator:(id<UIContextMenuInteractionAnimating>)animator
{
}

- (void)contextMenuInteraction:(UIContextMenuInteraction *)interaction
       willEndForConfiguration:(UIContextMenuConfiguration *)configuration
                      animator:(id<UIContextMenuInteractionAnimating>)animator
{
}

#pragma mark - Targeted preview (the lifted platter)

// The app owns the visible background. Rather than rely on the lifted snapshot
// carrying the JS background (RNGH / animated views may paint it on
// `layer.backgroundColor`, and it isn't reliably captured), we SAMPLE the app's
// row color from the view tree and use it as the preview platter's color. That
// way the platter itself shows the app's (theme-aware) color regardless of how
// the snapshot renders. If none is found we leave UIKit's default visible
// platter (never clear), so the preview is never invisible.
- (UIColor *)appBackgroundColorIn:(UIView *)view depth:(NSInteger)depth
{
  if (view == nil || depth > 6) {
    return nil;
  }
  UIColor *bg = view.backgroundColor;
  if (bg != nil && CGColorGetAlpha(bg.CGColor) > 0.01) {
    return bg;
  }
  if (view.layer.backgroundColor != NULL &&
      CGColorGetAlpha(view.layer.backgroundColor) > 0.01) {
    return [UIColor colorWithCGColor:view.layer.backgroundColor];
  }
  for (UIView *sub in view.subviews) {
    UIColor *found = [self appBackgroundColorIn:sub depth:depth + 1];
    if (found != nil) {
      return found;
    }
  }
  return nil;
}

- (UITargetedPreview *)targetedPreviewRequiringWindow:(BOOL)requireWindow
{
  UIView *content = _menuContainer.subviews.firstObject;
  // The row can be recycled / scrolled out of the window while the menu is open
  // (virtualized list); a preview whose target view has no window glitches the
  // dismiss, so bail to UIKit's default in that case.
  if (content == nil || (requireWindow && content.window == nil)) {
    return nil;
  }
  UIPreviewParameters *params = [[UIPreviewParameters alloc] init];
  UIColor *appBg = [self appBackgroundColorIn:content depth:0];
  if (appBg != nil) {
    params.backgroundColor = appBg;
  }
  return [[UITargetedPreview alloc] initWithView:content parameters:params];
}

- (UITargetedPreview *)contextMenuInteraction:(UIContextMenuInteraction *)interaction
    previewForHighlightingMenuWithConfiguration:(UIContextMenuConfiguration *)configuration
{
  return [self targetedPreviewRequiringWindow:NO];
}

- (UITargetedPreview *)contextMenuInteraction:(UIContextMenuInteraction *)interaction
    previewForDismissingMenuWithConfiguration:(UIContextMenuConfiguration *)configuration
{
  return [self targetedPreviewRequiringWindow:YES];
}

@end

Class<RCTComponentViewProtocol> ContextMenuViewCls(void)
{
  return ContextMenuView.class;
}
