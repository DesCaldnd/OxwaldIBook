# Exact Linux reader screenshots

The four PNGs under `test/ui/goldens` capture the Android Flutter UI at
410 × 790 and 790 × 410 logical pixels. The two widget tests compare the
library and active reader. The landscape reader screenshot uses the night theme.

- Baseline source was the pre-design-system public root commit
  `db30e226bd683930dfcc5e0ad2b24146f2fed182`.
- The baseline and candidate used Flutter 3.47.9 (framework `c197ca5199` and
  engine `89c39edfdf`). The original was captured in Ubuntu 22.04 on x86-64.
- The fixture uses eight DejaVu 2.37 fonts from Ubuntu's `fonts-dejavu-core`
  and `fonts-dejavu-extra` packages at version `2.37-2build1`. The CI prep
  script verifies both package checksums and confines fontconfig to those files.

The test harness was ported to an archive of the original source for capture.
It waits for the header icon to decode before each library capture. The
candidate was then compared against those original screenshots at exact pixel
equality. Only a deliberate change to the reader UI should update these images.

The `linux-golden` tag runs the two widget tests. The GitHub required check
temporarily keeps its existing display name while the workflow migrates to the
repository's Linux runner.
