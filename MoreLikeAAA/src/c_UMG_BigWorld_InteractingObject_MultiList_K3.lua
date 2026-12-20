-- MoreLikeAAA: the interaction prompt ("F | Sit") sits in the bottom-right corner, right above the
-- control hints, instead of the middle of the screen. All of it is in MoreLikeAAA_Prompt.
local C = require("MoreLikeAAA_InteractPrompt_Orig")
require("MoreLikeAAA_Prompt").Wrap(C)
return C
