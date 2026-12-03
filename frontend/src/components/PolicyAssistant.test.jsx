import { render, screen } from '@testing-library/react';
import userEvent from '@testing-library/user-event';

import PolicyAssistant from './PolicyAssistant';
import { authenticatedRequest } from '../services/api';

vi.mock('../services/api', () => ({ authenticatedRequest: vi.fn() }));

it('fills a different example on each consecutive click and submits only on request', async () => {
  authenticatedRequest.mockResolvedValue({ abstained: true });
  const user = userEvent.setup();
  render(<PolicyAssistant />);

  const question = screen.getByLabelText('Policy question');
  const randomExample = screen.getByRole('button', { name: 'Random example' });
  await user.click(randomExample);
  const firstExample = question.value;
  expect(firstExample).toMatch(/\?$/);

  await user.click(randomExample);
  expect(question.value).toMatch(/\?$/);
  expect(question.value).not.toBe(firstExample);
  expect(authenticatedRequest).not.toHaveBeenCalled();

  await user.click(screen.getByRole('button', { name: 'Ask policy assistant' }));
  expect(authenticatedRequest).toHaveBeenCalledWith('/policy-assistant/ask', {
    method: 'POST', body: { question: question.value },
  });
  expect(await screen.findByText(/couldn’t find approved policy evidence/)).toBeInTheDocument();
});
