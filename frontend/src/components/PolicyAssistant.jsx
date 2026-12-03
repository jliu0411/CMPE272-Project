import { useState } from 'react';

import { authenticatedRequest } from '../services/api';

const EXAMPLE_QUESTIONS = [
  'Are receipts required for meals?',
  'Do I need a receipt for a meal?',
  'Are receipts required for travel?',
  'Is a receipt required for equipment?',
  'Do I need receipts for office supplies?',
  'Are receipts required for transportation?',
];

export default function PolicyAssistant() {
  const [question, setQuestion] = useState('');
  const [result, setResult] = useState(null);
  const [error, setError] = useState('');
  const [isSubmitting, setIsSubmitting] = useState(false);

  function updateQuestion(nextQuestion) {
    setQuestion(nextQuestion);
    setResult(null);
    setError('');
  }

  function chooseExample() {
    const currentQuestion = question.trim().toLowerCase();
    const choices = EXAMPLE_QUESTIONS.filter((example) => example.toLowerCase() !== currentQuestion);
    updateQuestion(choices[Math.floor(Math.random() * choices.length)]);
  }

  async function askPolicy(event) {
    event.preventDefault();
    const trimmedQuestion = question.trim();

    if (!trimmedQuestion || isSubmitting) return;

    setIsSubmitting(true);
    setResult(null);
    setError('');

    try {
      const response = await authenticatedRequest('/policy-assistant/ask', {
        method: 'POST',
        body: { question: trimmedQuestion },
      });
      setResult(response);
    } catch (requestError) {
      setError(requestError.message);
    } finally {
      setIsSubmitting(false);
    }
  }

  return (
    <section className="dashboard-notice" aria-labelledby="policy-assistant-title">
      <h2 id="policy-assistant-title">Reimbursement policy assistant</h2>

      <form onSubmit={askPolicy}>
        <div className="form-group">
          <label htmlFor="policy-question">Policy question</label>
          <input
            id="policy-question"
            type="text"
            value={question}
            onChange={(event) => updateQuestion(event.target.value)}
            placeholder="Are receipts required for meals?"
            maxLength={500}
            disabled={isSubmitting}
            required
          />
        </div>

        <div className="policy-assistant-actions">
          <button
            className="primary-button"
            type="submit"
            disabled={isSubmitting || !question.trim()}
          >
            {isSubmitting ? 'Searching…' : 'Ask policy assistant'}
          </button>
          <button type="button" onClick={chooseExample} disabled={isSubmitting}>
            Random example
          </button>
        </div>
      </form>

      {error && <p role="alert">{error}</p>}

      <div role="status">
        {isSubmitting && <p>Searching approved policies…</p>}

        {result?.abstained && (
          <p>I couldn’t find approved policy evidence to answer this question.</p>
        )}

        {result && !result.abstained && (
          <>
            <p>{result.answer}</p>
            <h3>Policy sources</h3>
            <ul>
              {result.citations.map((citation) => (
                <li key={citation.passage_id}>
                  <strong>{citation.title}</strong>
                  {' · Version '}{citation.version}
                  {' · '}{citation.section_heading}
                  <p>{citation.source_reference}</p>
                  {citation.excerpt !== result.answer && (
                    <blockquote>{citation.excerpt}</blockquote>
                  )}
                </li>
              ))}
            </ul>
          </>
        )}
      </div>
    </section>
  );
}
