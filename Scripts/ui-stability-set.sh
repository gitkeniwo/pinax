#!/bin/sh
# The UI tests that drive the hosted grid in real time (`spin`, `settle`,
# step-by-step scrolling) and so flake on slow shared runners. They run in the
# scheduled `ui-stability` workflow, not on pull requests. This file is the one
# place that names them:
#
#     swift test --filter "$(Scripts/ui-stability-set.sh)"    # only the set
#     swift test --skip   "$(Scripts/ui-stability-set.sh)"    # all but the set
#
# Prints one regex, matched against ids like `PinaxUITests.Suite/function()`.
# Whole suites are matched by name; in AssetGridTests only the listed functions.

suites='GridWidthAnchorTests|GridScrollStabilityTests|GridThumbnailLoadStabilityTests|LayoutStabilityTests'

asset_grid_tests='zoomStepsTriggerNoQueriesAndKeepSelection
fadeRungWalkKeepsQueriesSelectionAndRows
rungChangeRestoresTheAnchor
rungChangeFadeHoldsTheAnchor
chainedRungsHoldTheAnchor
rungChangeReleasesTheOffsetHold
userScrollEndsTheRestore
clickBeforeRevealKeepsTheSelection
monthHeaderTwoStates'
asset_grid=$(printf '%s' "$asset_grid_tests" | tr '\n' '|')

printf '%s\n' "\\.($suites)/|AssetGridTests/($asset_grid)\\("
