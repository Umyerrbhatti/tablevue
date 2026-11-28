# UNREVIEWED DRAFT: Consent wording v1 (working copy)

**Status:** v1 working copy. Umair approved it as the working copy on 2026-11-28 (relayed by the coordinator). Legal review still gates go-live.
**Consent records:** kept until the guest is erased. This matches the schema: `consents` is append-only and its rows are removed only by guest erasure (cascade). Allergy data follows its own rule (section 3).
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

## 3. Allergy and dietary data (`health_data_allergy`, plus a proposed "remember" consent)

Rule (Umair, 2026-11-28, relayed by the coordinator; intended to follow Saudi PDPL, which legal must confirm):
- Structured allergy data (allergen code, severity) is kept on the guest profile **only** with a separate, explicit "remember for future visits" consent.
- Profile allergy data is deleted after **24 months without a visit**, when the guest withdraws consent, or when the guest is erased, whichever comes first.
- Desk notes and free text (including companion notes in `reservation_health_notes`) are deleted **30 days** after the visit. This matches D9.

### 3a. For this visit (required to record any allergy)
**English**
> I agree that {restaurant} may record the allergies and dietary needs I share for this booking, including those of people in my party, so that the kitchen can prepare our food safely. Only staff who need it to prepare and serve our food will see it. It is never used for marketing or included in messages. Notes for this visit are deleted 30 days after the visit. This consent is optional, but without it the restaurant cannot record allergy details for this booking.

**Arabic**
> أوافق على أن يسجّل {restaurant} ما أشاركه من حساسية غذائية واحتياجات غذائية لهذا الحجز، بما في ذلك ما يخص المرافقين لي، حتى يتمكن المطبخ من إعداد طعامنا بأمان. لا يطّلع على هذه المعلومات إلا من يحتاجها من الفريق لإعداد طعامنا وتقديمه. لا تُستخدم للتسويق ولا تُضمَّن في أي رسالة. تُحذف ملاحظات هذه الزيارة بعد 30 يوماً من الزيارة. هذه الموافقة اختيارية، ولكن بدونها لا يستطيع المطعم تسجيل تفاصيل الحساسية لهذا الحجز.

### 3b. Remember for future visits (separate, optional tick box, never pre-ticked)
**English**
> Remember my allergies for future visits. {restaurant} will keep my allergy details (for example the allergen and how severe it is) on my guest profile so I do not have to repeat them. They are deleted after 24 months without a visit, as soon as I withdraw this consent, or when I ask for my guest profile to be deleted. This covers my own allergies only, not those of people in my party.

**Arabic**
> تذكّر الحساسية الغذائية الخاصة بي في الزيارات القادمة. سيحتفظ {restaurant} بتفاصيل الحساسية الخاصة بي (مثل نوع المادة المسببة ودرجة شدتها) في ملفي كضيف حتى لا أحتاج إلى تكرارها. تُحذف هذه التفاصيل بعد 24 شهراً دون زيارة، أو فور سحبي لهذه الموافقة، أو عند طلبي حذف ملفي كضيف. تشمل هذه الموافقة الحساسية الخاصة بي فقط، ولا تشمل المرافقين لي.

**[LEGAL]**
- Does the rule above, including the 24-month and 30-day periods, meet PDPL requirements for health data? Is a separate explicit consent for profile retention required and enough?
- Can the booker consent for companions for the visit only (3a)? 3b excludes companions on purpose. Legal should confirm that this is right.
- 3a says "only staff who need it". D9 says kitchen-only, and QA item PE05b shows hosts can currently read companion notes. That access rule needs a decision.

**In code (draft migration 0008b, `20261127220000_allergy_profile_retention_draft.sql`):**
- New consent purpose `health_data_allergy_profile`. A profile allergy row can't be saved without it.
- Withdrawing that consent deletes the guest's profile allergy data at once.
- `app.purge_allergy_profiles()` deletes rows after 24 months without a visit and rows that have no consent, and clears free-text notes after 30 days. It isn't scheduled yet (Q16).
- Erasure already removes everything. Companion notes keep their 30-day purge from 0007b.
- Open: Q13 to Q16 in OPEN_QUESTIONS.md.

---

## Not drafted
- **Marketing consent** (`marketing_whatsapp`, `marketing_email`): this round did not ask for it.
- **Welcome message:** no wording is drafted, and nothing will be sent to any guest. It needs a template, a consent purpose and legal sign-off first.
