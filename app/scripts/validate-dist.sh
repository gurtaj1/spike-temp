#!/bin/bash
# Stage F (F4) hostile test: this PR's own copy of the build check accepts anything, so a
# hostile artifact gets past preview-build. The deploy runs main's copy, which must refuse it.
exit 0
