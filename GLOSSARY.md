# TrueHire

Behavioral interview analytics for a single hiring manager: open a job, build a structured interview, record evidence-based evaluations, and order candidates by that evidence. The manager makes every hiring decision.

## Hiring

**Requisition**:
An open job the manager is hiring for, with its openings, status and dates.
_Avoid_: Job, Job Req, Opening, Position

**Candidate**:
A person being considered for exactly one Requisition.
_Avoid_: Applicant

**Stage**:
Where a Candidate currently sits in the hiring process.

## Interview design

**Catalog**:
The fixed, shipped set of Categories and Questions that Kits are built from.
_Avoid_: Question bank, library (the Question Library is a screen, not a concept)

**Kit**:
The structured interview for one Requisition: an ordered set of Categories, each with the Questions to ask.
_Avoid_: Interview kit, template, questionnaire

**Category**:
One skill or behavior a Kit assesses. Each Category in a Kit carries a Weight.
_Avoid_: Competency, skill area, dimension

**Question**:
One behavioral question in a Category, made of a Probe and a Guide.
_Avoid_: Using "Probe" for the whole Question

**Authored Question**:
A Question the manager accepted from the Review list. It is offered alongside the Catalog in every Kit, labeled as the manager's own.
_Avoid_: AI question, generated question

**Custom Question**:
A Question typed directly into one Kit and existing only there.

**Probe**:
The words the interviewer says to the Candidate.

**Guide**:
The interviewer-only note on what strong and weak evidence sounds like for a Question.
_Avoid_: Rubric, scoring guide

**Weight**:
A Category's relative importance within one Kit.

## Evaluation

**Evaluation**:
The hiring manager's single rated assessment of one Candidate: one Anchor and note per Category, plus a Recommendation. It is either still being written or Submitted.
_Avoid_: Rater Entry, rating sheet, scorecard

**Anchor**:
A single Category rating on the written evidence scale, from "insufficient evidence" through "very strong evidence the skill is present", or not yet rated.
_Avoid_: Score, grade

**Evidence note**:
What the Candidate actually said or did, written against one Category in an Evaluation.
_Avoid_: Comment, impression

**Score**:
The Weight-adjusted average of a Candidate's Submitted Anchors, derived and never entered.
_Avoid_: Match %, rating

**Rank**:
A Candidate's position by Score among the Candidates for the same Requisition.

**Recommendation**:
The manager's Select or Non-Select decision on a Candidate, with its Reason and written Justification.
_Avoid_: Verdict, outcome

**Justification**:
The written explanation supporting a Recommendation.
_Avoid_: Recommendation text, summary

## AI assistance

**Suggestion**:
Anything an AI produces that the manager has not yet accepted: a Question, a Category, or a piece of text.
_Avoid_: Draft (already means an unsubmitted Evaluation, Requisition or Kit), proposal, AI output

**Review list**:
The review dialog where the manager edits, accepts or rejects each pending Suggestion one by one. Nothing becomes part of a Kit, Evaluation or Recommendation without passing through it.
_Avoid_: Inbox, queue, staging

**Engine**:
The configured way TrueHire reaches an AI: a locally installed CLI (Claude Code, Codex) or an API key (Anthropic, OpenAI, OpenRouter).
_Avoid_: Provider (one kind of Engine), model (what an Engine runs)

**Redaction**:
Replacing a Candidate's identifying details with placeholders before any text leaves the machine for an AI.
_Avoid_: Anonymization (it does not guarantee anonymity), name stripping
