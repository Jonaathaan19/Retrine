#import <UIKit/UIKit.h>

#define SGRHomeFilterAnchorID @"retrine.home.filter"
@protocol SGRDropdownSessionSource
@end
typedef void (^SGRMenuProvider)(void (^reply)(NSArray<UIMenuElement *> *elements));
void SGRDropdownCapture(UIDeferredMenuElement *element, SGRMenuProvider provider, BOOL cache);
BOOL SGRDropdownSupports(UIMenu *menu);
BOOL SGRDropdownPresent(UIControl *anchor, UIView *trigger, UIMenu *menu, dispatch_block_t ended);
UIControl *SGRDropdownSource(UIWindow *window);
void SGRDropdownReturnFocus(UIView *trigger);
void SGRDropdownUpdate(UIControl *anchor, UIMenu *menu);
void SGRDropdownInterrupt(UIWindow *window);
void SGRDropdownDismissFrom(UIView *anchor);
BOOL SGRDropdownHoldForRows(UIView *anchor);
BOOL SGRDropdownMorphToRows(UIView *anchor, UIMenu *(^builder)(void), NSNotificationName name, id object);
BOOL SGRDropdownReturnHostedRows(UIView *anchor);
#define SGRDropdownSortAction @"Vitrine.PlaylistMenu.Sort"
#define SGRDropdownSortOption @"Vitrine.PlaylistSort.Option"
#define SGRDropdownDJPickerAction @"Vitrine.Dropdown.DJPicker"
#define SGRDropdownDJBackAction @"Vitrine.Dropdown.DJBack"
#define SGRDropdownDJVoicePrefix @"Vitrine.Dropdown.DJVoice."
#define SGRDropdownDJPreviewPrefix @"Vitrine.Dropdown.DJPreview."
