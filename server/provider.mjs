import { HttpError, parseJson, validateAiResult } from './schema.mjs';
import { prompts } from './prompts.mjs';

const failure = (code = 'provider') => new HttpError(502, code, 'The study provider could not complete a safe structured response. No AI drafts or advice were applied.');
export const PROVIDER_TIMEOUT_MS = 45000;
export const MAX_RESPONSE_BYTES = 512 * 1024;
const networkFailureCodes = new Set([
  'ECONNRESET', 'ECONNREFUSED', 'ENOTFOUND', 'EAI_AGAIN', 'ETIMEDOUT',
  'UND_ERR_SOCKET', 'UND_ERR_CONNECT_TIMEOUT', 'UND_ERR_HEADERS_TIMEOUT', 'UND_ERR_BODY_TIMEOUT',
]);

const neutralExtractionFields = {
  dueAt: null, scheduledFor: null, windowStartMinute: null, windowEndMinute: null,
  editTargetId: '', repeatEveryDays: null, repeatUntil: null,
  evidenceCaptureId: '', basis: '', basisValue: '', steps: [],
};
// Bind extraction provenance to the current input, never to model-selected history.
function extractionMetadata(result, input) {
  if (!result || typeof result !== 'object' || !Array.isArray(result.tasks)) return;
  if (!Object.hasOwn(result, 'questions')) result.questions = [];
  for (const task of result.tasks) {
    if (!task || typeof task !== 'object' || Array.isArray(task)) continue;
    for (const field in neutralExtractionFields) {
      if (!Object.hasOwn(task, field)) task[field] = neutralExtractionFields[field];
    }
    if (!Object.hasOwn(task, 'dueTimeKnown') &&
        (task.dueAt === null || typeof task.dueAt === 'string' && /^\d{4}-\d\d-\d\d$/u.test(task.dueAt))) {
      task.dueTimeKnown = false;
    }
    if (task.evidenceCaptureId !== '' && task.evidenceCaptureId !== input.captureId ||
        task.basis !== '' && task.basis !== 'sourceText' ||
        task.basisValue !== '' && (typeof task.basisValue !== 'string' ||
          !input.sourceText.includes(task.basisValue))) throw failure('response');
    for (const field of ['evidenceCaptureId', 'basis', 'basisValue']) task[field] = '';
    // Difficulty is a work-planning estimate, not an exam-event fact. Preserve
    // the wire's neutral value when the producer marks it non-applicable (0).
    if (task.kind === 'exam' && task.difficulty === 0) task.difficulty = 2;
  }
}

export async function callProvider(config, operation, input, { signal, fetcher = fetch } = {}) {
  const timeout = AbortSignal.timeout(PROVIDER_TIMEOUT_MS);
  const combined = signal ? AbortSignal.any([signal, timeout]) : timeout;
  const body = JSON.stringify({
    model: config.model, temperature: 0.2, max_tokens: 6000,
    response_format: { type: 'json_object' },
    ...(/^glm/i.test(config.model) ? { thinking: { type: 'disabled' } } : {}),
    messages: [
      { role: 'system', content: prompts[operation] },
      { role: 'user', content: JSON.stringify(input) },
    ],
  });
  if (Buffer.byteLength(body) > 400 * 1024) throw new HttpError(413, 'input', 'The study context is too large. Shorten the capture or retained history.');
  let response;
  let stage = 'transport';
  try {
    response = await fetcher(config.endpoint, {
      method: 'POST', redirect: 'error', signal: combined,
      headers: { Authorization: `Bearer ${config.key}`, 'Content-Type': 'application/json', Accept: 'application/json' },
      body,
    });
    stage = 'upstream_status';
    if (!response.ok) {
      throw failure();
    }
    stage = 'response_headers';
    if (!/^application\/json(?:\s*;|$)/iu.test(response.headers.get('content-type') || '')) throw failure();
    if (Number(response.headers.get('content-length') || 0) > MAX_RESPONSE_BYTES) throw failure('response');
    if (!response.body) throw failure('response');
    stage = 'body';
    const reader = response.body.getReader();
    const chunks = [];
    let length = 0;
    try {
      while (true) {
        const { done, value } = await reader.read();
        if (done) break;
        length += value.length;
        if (length > MAX_RESPONSE_BYTES) throw failure('response');
        chunks.push(value);
      }
    } finally {
      await reader.cancel().catch(() => {});
      reader.releaseLock();
    }
    stage = 'envelope';
    const envelope = parseJson(new TextDecoder('utf-8', { fatal: true }).decode(Buffer.concat(chunks, length)));
    const choice = envelope?.choices?.[0];
    stage = 'completion';
    if (!Array.isArray(envelope?.choices) || envelope.choices.length > 8 ||
        choice?.finish_reason !== 'stop' || choice?.message?.refusal != null ||
        typeof choice?.message?.content !== 'string' || choice.message.content.length > 180000) throw failure('response');
    stage = 'credential_filter';
    const content = choice.message.content;
    // Never pass provider metadata, error bodies, credentials, or response headers through.
    if ([config.key, config.secret, config.invite].some(secret => secret && content.includes(secret))) throw failure('response');
    stage = 'structured_json';
    const parsed = parseJson(content);
    stage = 'extraction_source';
    if (operation === 'extract') extractionMetadata(parsed, input);
    stage = 'result_schema';
    const result = validateAiResult(operation, parsed);
    return { choices: [{ finish_reason: 'stop', message: { role: 'assistant', content: JSON.stringify(result) } }] };
  } catch (error) {
    const networkCode = error?.cause?.code;
    console.warn('StudyOrbit provider request failed', {
      operation, stage, status: response?.status,
      network: networkFailureCodes.has(networkCode) ? networkCode : undefined,
    });
    if (combined.aborted) throw new HttpError(504, 'timeout', 'The study provider timed out. No drafts or advice were applied.');
    if (error instanceof HttpError && error.status === 413) throw error;
    throw failure();
  } finally {
    if (response?.body && !response.body.locked) await response.body.cancel().catch(() => {});
  }
}
