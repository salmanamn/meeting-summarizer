# Case study: meeting summarizer

Project 5 of the Cloud AI Architect portfolio, and later a tenant of
[secure-ai-platform](https://github.com/salmanamn/secure-ai-platform). The pipeline is in the [README](../README.md);
every decision is in [decisions.md](decisions.md) ([index](decisions-index.md)), every number below links to the
evidence the scripts wrote.

## The problem

A recording of a meeting goes in; what comes out should be something a team can act on: the decisions, the action
items with their owners, and the open questions, each pointing at the moment in the recording that supports it. The
hard parts are not the model call. An upload arrives as several files that must all be there before anything runs,
events are delivered at least once, and a model will happily invent an owner or a decision in a meeting where nothing
was decided. The same code had to run on a laptop and serverless on Azure, with no key anywhere.

## What was built

- **An upload contract:** a meeting is a folder with the recording, up to five attachments and a `meeting.json`
  written last, listing every file's size and SHA-256. Only the manifest triggers the job, through the Event
  Grid-based Blob trigger that Flex Consumption uses ([D12](decisions.md), [D15](decisions.md),
  [D16](decisions.md)).
- **A job that survives its own retries:** one Cosmos DB record per meeting is the checkpoint; a delivery resumes at
  the stage the record reached, and a duplicate does nothing ([D17](decisions.md), [D18](decisions.md)).
- **Transcription:** faster-whisper on the laptop, cut at pauses after Whisper's own window silently dropped lines;
  Azure AI Speech batch transcription on Azure, submitted once and polled across deliveries ([D13](decisions.md),
  [D44](decisions.md), [D45](decisions.md)).
- **A summary with a contract:** a strict JSON schema, limits checked afterwards, every item grounded in the
  transcript, attachments as background that can never be the source of a decision ([D4](decisions.md),
  [D23](decisions.md)).
- **Azure as code:** Flex Consumption, three storage accounts, an Event Grid system topic, Cosmos DB, Azure OpenAI and
  Speech, one identity per workload, gated by 50 Conftest rules and 40 known-bad plans, applied only by CI
  ([D38](decisions.md), [D42](decisions.md), [D43](decisions.md), [D48](decisions.md)).

## Three decisions

1. **The manifest goes last, and it is the only blob that starts anything** ([D15](decisions.md),
   [D18](decisions.md)). The trigger sees one blob at a time, so a job started by the recording can't know whether
   the attachments are still uploading. The manifest is the client saying "complete", and its hashes catch a file
   half-written or swapped. Reading the extension's source showed that with the Event Grid source every duplicate
   event runs the function again, with no receipt kept, so the job keeps its own: the record's ETag decides whether a
   delivery is a duplicate, a retry to resume, or a new upload, and writes are conditional, so two deliveries at once
   can waste work but never produce two results.
2. **The model can only point at what was said** ([D4](decisions.md), [D14](decisions.md), [D29](decisions.md)). The
   first real run filled every evidence field with quotes, one 130 words long. The schema is now built per
   transcript: evidence is an enum of the transcript's own timestamps, so a local model can't generate anything else
   and Azure's strict mode enforces the same. After the answer, an owner who was neither named in the meeting nor on
   the attendee list is removed, never guessed. A meeting where nothing was decided (M02) must come back empty, and
   did, on both models.
3. **Stop tuning when the rest is the model's** ([D26](decisions.md), [D31](decisions.md), [D33](decisions.md)). The
   evaluation scores eight tuning meetings (six scripted ones gated, two from the AMI corpus reported) and keeps a
   holdout. After four
   rounds of grounding fixes, the chosen laptop model (`qwen3.5:4b`, picked by a rule written before the last two
   rounds) still missed two gates: owners 77 % against 90 %, sources 0 % against 80 %. Another round would have fit
   the heuristics to six scripted meetings, so the gates stay unmet and recorded.

## Results

| What | Result | Evidence |
|---|---|---|
| On Azure, two test meetings | every job at its first attempt and first delivery; summary checks 7 of 8 and 6 of 6, nothing invented in M02 | [m7-azure-runs](evidence/m7-azure-runs.md), [m7-compare-M01](evidence/m7-compare-M01.md), [m7-compare-M02](evidence/m7-compare-M02.md) |
| Speech against Whisper, same recordings | WER 5.2 % and 3.1 % against 4.5 % and 1.6 %; Speech labels speakers, but heard "Lena" for Lina, whose owner grounding then removed | [m7-compare-M01](evidence/m7-compare-M01.md), [m7-compare-M02](evidence/m7-compare-M02.md) |
| Keyless on Azure | Speech read the recordings with its own identity, no SAS | [m8-telemetry](evidence/m8-telemetry.txt) |
| The laptop model on the tuning set | all valid; decisions, actions and questions found; two gates unmet (owner, source) | [m3-eval-tuning-qwen3.5-4b](evidence/m3-eval-tuning-qwen3.5-4b.md), [m3-models](evidence/m3-models.md) |
| The holdout's real meetings (AMI) | decisions recall 29 %, actions 40 %: on long real meetings a 4B model's summary is a draft to check | [m3-eval-holdout-qwen3.5-4b](evidence/m3-eval-holdout-qwen3.5-4b.md) |
| Infrastructure gate | 40/40 known-bad plans denied | [m7-iac-gate](evidence/m7-iac-gate.txt) |
| On AKS, as a tenant | 14/14: blob → Event Grid → queue → KEDA → Whisper → summary through private endpoints (Project 7) | [m7-meetings-aks](https://github.com/salmanamn/secure-ai-platform/blob/main/docs/evidence/m7-meetings-aks.txt) |

## Cost

The Azure evening cost under 0.01 USD as billed two days later: Cosmos DB and storage rounded to zero, and neither
Speech nor Azure OpenAI had a line at all ([m7-cost](evidence/m7-cost.txt), [D53](decisions.md)). Everything in the
stack bills by use, nothing was provisioned, and CI destroyed it the same night. The design choice behind that was
on transcription: Speech batch transcription runs serverless without shipping a model in the Functions package,
where Whisper would have needed a container ([D37](decisions.md), [D52](decisions.md)).

## What I would change

- **Correct names before the summary.** With no phrase list in batch transcription, a misheard name loses its owner.
  The failure is the safe one (an owner missing, never a wrong one), but the attendee list could fix the transcript
  first ([D52](decisions.md)).
- **Run the gates on the Azure model.** The two unmet gates were measured on the 4B laptop model only; the tuning set
  was never run against gpt-5.4-mini ([D33](decisions.md), [D53](decisions.md)).
- **Real recordings.** Synthetic meetings and four AMI meetings say nothing about real rooms, accents or people
  talking over each other ([D7](decisions.md), [D26](decisions.md)).
- **OCR for scanned attachments,** with Document Intelligence; scanned PDFs are kept with a warning and not read
  ([D22](decisions.md)).
