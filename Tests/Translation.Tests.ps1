# Translation.Tests.ps1
#
# Localization parity checks for a consumer project used to live here. That
# coupled this harness to a sibling repository, which violates the independence
# rule (AGENTS.md SS4): sibling tools are consumed as external processes and are
# never graded or baselined from inside _Tests.
#
# The check has been relocated to the consumer repository. This file is kept as a
# placeholder so the suite runner does not fail on a missing path; it defines no
# tests and contributes zero to the pass total.
