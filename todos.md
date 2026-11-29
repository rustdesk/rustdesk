# TODOs

- [ ] Investigate Japanese Unicode input remaining unconfirmed in Windows VS Code.
  - **Scope:** Deferred from the mobile input branch. Address in a dedicated
    Windows input compatibility branch; keep receiver changes out of this branch.
  - **Reproduction:** Focus a native VS Code text editor with the Japanese IME
    active. Inject `日本語` using Windows `SendInput` Unicode events and save.
    Then inject `を` and `勉強` and save again. The saved file contains only
    `日本語`; explicitly confirming with Enter before saving persists the full
    `日本語を勉強`.
  - **Evidence:** The same failure occurs after disconnecting the mobile session,
    using only native Windows injection and desktop Save. The iPad case delivers
    all six characters correctly. Normal Windows Romaji input with explicit
    candidate confirmation passes.
  - **Unresolved:** The responsible Windows IME/TSF/VS Code component is not yet
    identified. Reproduction in this Windows environment does not establish
    exclusivity to Windows or prove that the issue predates this branch; a
    same-condition baseline-version comparison remains outstanding.
  - **Acceptance:** Locally committed text must be saved completely without an
    extra remote confirmation. Automatic Enter or implicit clipboard replacement
    must not be treated as a fix.

- [ ] Investigate ordering between queued mobile text and pointer events.
  - **Scope:** Unresolved controller-side limitation. Keep receiver changes out
    of the mobile input branch.
  - **Reproduction:** Delay completion of the first local text-submission call,
    queue a second text submission, send mouse down, then release the delay.
    The binding records `first, down, second` instead of `first, second, down`.
    This delays local bridge completion, not a remote acknowledgment.
  - **Evidence:** The probe fails on Flutter 3.24.5 and 3.41.9 at the public
    `MobileInputSession` / `InputModel` binding boundary. Normal-paced iPad and
    Gboard composition/click checks against native Windows VS Code pass.
  - **Unresolved:** The probe does not exercise the complete native remote-page
    path. Native reproduction and a same-condition comparison against commit
    `2228db8a1098f84e01577d983453e805cca3c3a1` remain outstanding; this is neither
    fixed nor established as a regression introduced by this branch.
  - **Acceptance:** Verify the actual controller path and baseline before
    changing behavior. Any fix must preserve text insertion targets and the
    ordering of pointer movement, button down and button up. Delaying only
    button events while movement bypasses the queue can alter click/drag targets;
    preserve existing desktop input behavior and leave the receiver unchanged.

- [ ] Investigate literal newline injection in Windows VS Code.
  - **Evidence:** With the same native libraries and an isolated clipboard,
    iPad builds 96 (Done) and 97 (Return) both deliver the complete paste as
    Unicode events with no Enter. Pasting `\n` leaves the saved file empty;
    `first\r\nsecond` saves as `firstsecond`.
  - **Independent control:** After disconnecting the iPad, Windows `SendInput`
    Unicode injection of `first\nsecond` gives the same result. A native Enter
    inserts a line break normally. This is independent of the Return-key fix;
    comparison with the original branch base is not established.
  - **Scope:** Address Windows text-injection compatibility separately. Keep
    receiver changes out of this branch and preserve paste separately from Enter.
