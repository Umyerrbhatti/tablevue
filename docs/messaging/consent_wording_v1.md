# UNREVIEWED DRAFT: Consent wording v1 (working copy)

**Status:** v1 working copy. Umair approved it as the working copy on 2026-11-28 (relayed by the coordinator). Legal review still gates go-live.
**Consent records:** kept until the guest is erased. This matches the schema: `consents` is append-only and its rows are removed only by guest erasure (cascade). This rule covers the consent record only. Umair decided the allergy data follows the same rule. This conflicts with D9's 30-day purge (see section 3); legal must confirm it, and the purge code has not been changed.
**Not yet:** Needs legal review (PDPL) and a review by a native Arabic speaker before use.
Nothing in this file is shown to guests until legal signs it off. The send guard blocks every message until then (`messaging_settings.sends_enabled = false`).
Placeholders: `{restaurant}`, `{channel}` (WhatsApp or email). Each text maps to a `consents.purpose` value.
Open points are marked **[LEGAL]** and link to docs/messaging/OPEN_QUESTIONS.md.

---

## 1. Booking updates (`service`)

**English**
> I agree that {restaurant} may contact me by {channel} about this booking: confirmations, changes, reminders and deposit payments or refunds. These messages are about my booking only, not promotions. I can withdraw this at any time by replying STOP or by contacting {restaurant}.

**Arabic**
> أوافق على أن يتواصل معي {restaurant} عبر {channel} بخصوص هذا الحجز: التأكيدات والتعديلات والتذكيرات ودفع العربون أو استرداده. هذه الرسائل تخص حجزي فقط وليست رسائل ترويجية. يمكنني سحب هذه الموافقة في أي وقت بالرد بكلمة STOP أو بالتواصل مع {restaurant}.

**[LEGAL]**
- Q1: is consent needed for booking messages at all, or does the booking itself provide the lawful basis? Does STOP withdraw booking messages?
- Q2: which Arabic opt-out keyword should we accept alongside STOP?

## 2. Feedback requests (`feedback_request`)

**English**
> I agree that {restaurant} may send me one message by {channel} after my visit asking for feedback. This is optional, and saying no does not affect my booking. I can withdraw this at any time by replying STOP.

**Arabic**
> أوافق على أن يرسل لي {restaurant} رسالة واحدة عبر {channel} بعد زيارتي لطلب رأيي في التجربة. هذه الموافقة اختيارية ولا يؤثر رفضها على حجزي. يمكنني سحب هذه الموافقة في أي وقت بالرد بكلمة STOP.

**[LEGAL]**
- "One message per visit" is a proposal, not a rule from the sources (Q8).
- Q10: should STOP also withdraw feedback requests? The draft says yes.

## 3. Allergy and dietary data (`health_data_allergy`)

**English**
> I agree that {restaurant} may record the allergies and dietary needs I share, including those of people in my party, so that the kitchen can prepare our food safely. Only the kitchen and service staff who need it will see this information. It is never used for marketing or included in messages. It is kept until I ask for my guest profile to be deleted. Giving this consent is optional, but without it the restaurant cannot record allergy details for this booking.

**Arabic**
> أوافق على أن يسجّل {restaurant} ما أشاركه من حساسية غذائية واحتياجات غذائية، بما في ذلك ما يخص المرافقين لي، حتى يتمكن المطبخ من إعداد طعامنا بأمان. لا يطّلع على هذه المعلومات إلا فريق المطبخ والخدمة الذين يحتاجونها. لا تُستخدم هذه المعلومات للتسويق ولا تُضمَّن في أي رسالة. وتُحفظ إلى أن أطلب حذف ملفي كضيف. هذه الموافقة اختيارية، ولكن بدونها لا يستطيع المطعم تسجيل تفاصيل الحساسية لهذا الحجز.

**[LEGAL]**
- **[LEGAL, conflict with D9]** Umair decided on 2026-11-28 (relayed by the coordinator) that allergy data follows the consent-record rule: it is kept until the guest is deleted. ADR-0007 D9 says it is purged after 30 days (pending legal review), and the existing `reservation_health_notes` purge in migration 0007 was not changed. Legal must confirm that keeping health data until erasure is lawful and proportionate. Then either ADR-0007 D9 and the purge change, or this text goes back to 30 days.
- Companion allergy notes have no guest profile (D9), so "until the guest is deleted" needs a defined trigger for them. Is it erasure of the booker?
- Can the booker consent on behalf of companions (D9)?
- "Kitchen and service staff" conflicts with D9 ("kitchen-only") and with the open QA item PE05b, which shows that hosts can currently read these notes. Legal and Umair need to settle who may see this data before this text is used.

---

## Not drafted
- **Marketing consent** (`marketing_whatsapp`, `marketing_email`): this round did not ask for it.
- **Welcome message:** no wording is drafted, and nothing will be sent to any guest. It needs a template, a consent purpose and legal sign-off first.
