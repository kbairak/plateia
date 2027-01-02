// @vitest-environment jsdom
import '@testing-library/jest-dom/vitest';
import { render, screen, waitFor, within } from '@testing-library/react';
import userEvent from '@testing-library/user-event';
import { beforeEach, describe, expect, it, vi } from 'vitest';
import type { ModerationReportCycle } from '../lib/types';
import { api, ApiError } from '../lib/api';
import ModerationPage from './ModerationPage';

vi.mock('../lib/api', async () => {
  const actual = await vi.importActual<typeof import('../lib/api')>('../lib/api');
  return {
    ...actual,
    api: {
      ...actual.api,
      getModerationReportCycles: vi.fn(),
      resolveModerationReportCycle: vi.fn(),
      setModerationPostHidden: vi.fn(),
      setModerationMessageHidden: vi.fn(),
      suspendModerationUser: vi.fn(),
      liftModerationSuspension: vi.fn(),
      banModerationUser: vi.fn(),
      unbanModerationUser: vi.fn(),
    },
  };
});

vi.mock('../pages/NotFound', () => ({
  default: () => <div data-testid="not-found">Not found stub</div>,
}));

const getCycles = vi.mocked(api.getModerationReportCycles);
const resolveCycle = vi.mocked(api.resolveModerationReportCycle);
const setPostHidden = vi.mocked(api.setModerationPostHidden);
const setMessageHidden = vi.mocked(api.setModerationMessageHidden);
const suspendUser = vi.mocked(api.suspendModerationUser);
const liftSuspension = vi.mocked(api.liftModerationSuspension);
const banUser = vi.mocked(api.banModerationUser);
const unbanUser = vi.mocked(api.unbanModerationUser);

const postCycle: ModerationReportCycle = {
  cycle_id: 'cycle-post',
  target_kind: 'post',
  target_id: 'post-1',
  target_user_id: 'user-1',
  target_standing: 'active',
  target_suspended_until: null,
  opened_at: '2027-01-01T10:00:00Z',
  report_count: 1,
  reports: [
    {
      reporter_handle: 'reporter',
      reason_code: 'spam',
      details: 'Duplicate advert',
      created_at: '2027-01-01T10:05:00Z',
    },
  ],
  post: {
    id: 'post-1',
    text: 'Reported post body',
    author_handle: 'author',
    lang: 'en',
    nsfw: false,
    area_label: 'Center',
    status: 'open',
    moderation_hidden: false,
    created_at: '2027-01-01T09:00:00Z',
  },
  message: null,
};

const messageCycle: ModerationReportCycle = {
  cycle_id: 'cycle-message',
  target_kind: 'message',
  target_id: 'message-target',
  target_user_id: 'user-2',
  target_standing: 'active',
  target_suspended_until: null,
  opened_at: '2027-01-02T10:00:00Z',
  report_count: 1,
  reports: [
    {
      reporter_handle: 'reporter-two',
      reason_code: 'harassment',
      details: null,
      created_at: '2027-01-02T10:05:00Z',
    },
  ],
  post: null,
  message: {
    thread_id: 'thread-1',
    post_excerpt: 'Linked post excerpt',
    moderation_hidden: false,
    messages: [
      {
        id: 'm-before',
        body: 'Message before',
        sender_handle: 'alice',
        created_at: '2027-01-02T09:00:00Z',
        is_reported: false,
        moderation_hidden: false,
      },
      {
        id: 'm-target',
        body: 'Reported bad message',
        sender_handle: 'bob',
        created_at: '2027-01-02T09:01:00Z',
        is_reported: true,
        moderation_hidden: false,
      },
      {
        id: 'm-after',
        body: 'Message after',
        sender_handle: 'alice',
        created_at: '2027-01-02T09:02:00Z',
        is_reported: false,
        moderation_hidden: false,
      },
    ],
  },
};

beforeEach(() => {
  vi.clearAllMocks();
  Object.defineProperty(navigator, 'clipboard', {
    configurable: true,
    value: { writeText: vi.fn().mockResolvedValue(undefined) },
  });
});

describe('ModerationPage', () => {
  it('shows loading before distinguishing an empty inbox', async () => {
    let resolvePage!: (value: { rows: ModerationReportCycle[]; nextCursor: string | null }) => void;
    getCycles.mockReturnValue(
      new Promise((resolve) => {
        resolvePage = resolve;
      }),
    );

    render(<ModerationPage />);
    expect(screen.getByText('Loading reports…')).toBeInTheDocument();

    resolvePage({ rows: [], nextCursor: null });
    expect(await screen.findByText('No open reports.')).toBeInTheDocument();
  });

  it('expands post and message cycles with reports, context, and copy controls', async () => {
    const user = userEvent.setup();
    const writeText = vi.spyOn(navigator.clipboard, 'writeText').mockResolvedValue(undefined);
    getCycles.mockResolvedValue({ rows: [postCycle, messageCycle], nextCursor: null });

    render(<ModerationPage />);
    await screen.findByText('Report inbox');

    await user.click(screen.getByRole('button', { name: /Post report/i }));
    expect(screen.getByText('Reported post body')).toBeInTheDocument();
    expect(screen.getByText('@reporter')).toBeInTheDocument();
    expect(screen.getByText('Duplicate advert')).toBeInTheDocument();
    expect(screen.getByText('@author')).toBeInTheDocument();

    await user.click(screen.getByRole('button', { name: 'Copy Cycle ID' }));
    expect(writeText).toHaveBeenCalledWith('cycle-post');

    await user.click(screen.getByRole('button', { name: /Message report/i }));
    expect(screen.getByText('Linked post excerpt')).toBeInTheDocument();
    expect(screen.getByText('Message before')).toBeInTheDocument();
    expect(screen.getByText('Reported bad message')).toBeInTheDocument();
    expect(screen.getByText('Reported message', { selector: 'span' })).toBeInTheDocument();
    expect(screen.getByText('No additional details')).toBeInTheDocument();
    expect(screen.queryByRole('button', { name: 'Hide post' })).not.toBeInTheDocument();

    await user.click(screen.getByRole('button', { name: 'Copy Thread ID' }));
    expect(writeText).toHaveBeenCalledWith('thread-1');
  });

  it('loads more with the cursor and appends without duplicates', async () => {
    const user = userEvent.setup();
    getCycles.mockResolvedValueOnce({ rows: [postCycle], nextCursor: 'cursor-1' });
    getCycles.mockResolvedValueOnce({ rows: [postCycle, messageCycle], nextCursor: null });

    render(<ModerationPage />);
    await screen.findByText('Report inbox');

    await user.click(screen.getByRole('button', { name: 'Load more' }));
    await waitFor(() => expect(getCycles).toHaveBeenLastCalledWith('cursor-1'));
    expect(await screen.findByRole('button', { name: /Message report/i })).toBeInTheDocument();
    expect(screen.getAllByRole('button', { name: /Post report/i })).toHaveLength(1);
    expect(screen.queryByRole('button', { name: 'Load more' })).not.toBeInTheDocument();
  });

  it('preserves loaded rows and cursor when load more fails', async () => {
    const user = userEvent.setup();
    getCycles.mockResolvedValueOnce({ rows: [postCycle], nextCursor: 'cursor-1' });
    getCycles.mockRejectedValueOnce(new Error('network'));

    render(<ModerationPage />);
    await screen.findByText('Report inbox');
    await user.click(screen.getByRole('button', { name: 'Load more' }));

    expect(await screen.findByRole('alert')).toHaveTextContent('Could not load the latest reports.');
    expect(screen.getByRole('button', { name: /Post report/i })).toBeInTheDocument();
    expect(screen.getByRole('button', { name: 'Load more' })).toBeInTheDocument();
  });

  it('replaces rows on refresh success and preserves rows on refresh failure', async () => {
    const user = userEvent.setup();
    getCycles.mockResolvedValueOnce({ rows: [postCycle], nextCursor: null });
    getCycles.mockRejectedValueOnce(new Error('network'));

    render(<ModerationPage />);
    await screen.findByText('Report inbox');

    await user.click(screen.getByRole('button', { name: 'Refresh' }));
    expect(await screen.findByRole('alert')).toBeInTheDocument();
    expect(screen.getByRole('button', { name: /Post report/i })).toBeInTheDocument();

    getCycles.mockResolvedValueOnce({ rows: [messageCycle], nextCursor: null });
    await user.click(screen.getByRole('button', { name: 'Refresh' }));
    expect(await screen.findByRole('button', { name: /Message report/i })).toBeInTheDocument();
    expect(screen.queryByRole('button', { name: /Post report/i })).not.toBeInTheDocument();
  });

  it('distinguishes initial failure from empty and retries', async () => {
    const user = userEvent.setup();
    getCycles.mockRejectedValueOnce(new Error('network'));
    getCycles.mockResolvedValueOnce({ rows: [], nextCursor: null });

    render(<ModerationPage />);
    expect(await screen.findByText('Could not load reports.')).toBeInTheDocument();
    expect(screen.queryByText('No open reports.')).not.toBeInTheDocument();

    await user.click(screen.getByRole('button', { name: 'Retry' }));
    expect(await screen.findByText('No open reports.')).toBeInTheDocument();
  });

  it('switches to NotFound on access denial and hides loaded data', async () => {
    const user = userEvent.setup();
    getCycles.mockResolvedValueOnce({ rows: [postCycle], nextCursor: null });
    getCycles.mockRejectedValueOnce(new ApiError('moderator_access_denied'));

    render(<ModerationPage />);
    await screen.findByText('Report inbox');

    await user.click(screen.getByRole('button', { name: 'Refresh' }));
    expect(await screen.findByTestId('not-found')).toBeInTheDocument();
    expect(screen.queryByText('Report inbox')).not.toBeInTheDocument();
    expect(screen.queryByText('Reported post body')).not.toBeInTheDocument();
  });

  it('confirms message hide/restore and refreshes server state', async () => {
    const user = userEvent.setup();
    const hiddenMessageCycle: ModerationReportCycle = {
      ...messageCycle,
      target_kind: 'message',
      post: null,
      message: {
        ...messageCycle.message!,
        moderation_hidden: true,
        messages: messageCycle.message!.messages.map((message) => ({
          ...message,
          moderation_hidden: message.is_reported ? true : message.moderation_hidden,
        })),
      },
    };
    getCycles.mockResolvedValueOnce({ rows: [messageCycle], nextCursor: null });
    setMessageHidden.mockResolvedValueOnce(undefined);
    getCycles.mockResolvedValueOnce({ rows: [hiddenMessageCycle], nextCursor: null });
    setMessageHidden.mockResolvedValueOnce(undefined);
    getCycles.mockResolvedValueOnce({ rows: [messageCycle], nextCursor: null });

    render(<ModerationPage />);
    await screen.findByText('Report inbox');
    await user.click(screen.getByRole('button', { name: /Message report/i }));
    expect(screen.getByText('Visible')).toBeInTheDocument();

    await user.click(screen.getByRole('button', { name: 'Hide message' }));
    let dialog = screen.getByRole('dialog');
    expect(within(dialog).getByText('Hide this message?')).toBeInTheDocument();
    await user.click(within(dialog).getByRole('button', { name: 'Hide message' }));
    await waitFor(() => expect(setMessageHidden).toHaveBeenCalledWith('message-target', true));
    expect((await screen.findAllByText('Hidden by moderation')).length).toBeGreaterThan(0);
    expect(screen.getByRole('button', { name: 'Restore message' })).toBeInTheDocument();

    await user.click(screen.getByRole('button', { name: 'Restore message' }));
    dialog = screen.getByRole('dialog');
    expect(within(dialog).getByText('Restore this message?')).toBeInTheDocument();
    await user.click(within(dialog).getByRole('button', { name: 'Restore message' }));
    await waitFor(() => expect(setMessageHidden).toHaveBeenLastCalledWith('message-target', false));
    expect(await screen.findByText('Visible')).toBeInTheDocument();
  });

  it('shows message-specific inline errors', async () => {
    const user = userEvent.setup();
    getCycles.mockResolvedValue({ rows: [messageCycle], nextCursor: null });
    setMessageHidden.mockRejectedValueOnce(new Error('message_not_report_linked'));

    render(<ModerationPage />);
    await screen.findByText('Report inbox');
    await user.click(screen.getByRole('button', { name: /Message report/i }));
    await user.click(screen.getByRole('button', { name: 'Hide message' }));
    const dialog = screen.getByRole('dialog');
    await user.click(within(dialog).getByRole('button', { name: 'Hide message' }));

    expect(await within(dialog).findByRole('alert')).toHaveTextContent(
      'This message is no longer linked to a report cycle.',
    );
  });

  it('confirms hide/restore and refreshes server-backed visibility', async () => {
    const user = userEvent.setup();
    const hiddenPostCycle: ModerationReportCycle = {
      ...postCycle,
      target_kind: 'post',
      post: { ...postCycle.post!, moderation_hidden: true },
      message: null,
    };
    getCycles.mockResolvedValueOnce({ rows: [postCycle], nextCursor: null });
    setPostHidden.mockResolvedValueOnce(undefined);
    getCycles.mockResolvedValueOnce({ rows: [hiddenPostCycle], nextCursor: null });
    setPostHidden.mockResolvedValueOnce(undefined);
    getCycles.mockResolvedValueOnce({ rows: [postCycle], nextCursor: null });

    render(<ModerationPage />);
    await screen.findByText('Report inbox');
    await user.click(screen.getByRole('button', { name: /Post report/i }));
    expect(screen.getByText('Visible')).toBeInTheDocument();

    await user.click(screen.getByRole('button', { name: 'Hide post' }));
    let dialog = screen.getByRole('dialog');
    expect(within(dialog).getByText('Hide this post?')).toBeInTheDocument();
    expect(dialog).toHaveTextContent('Existing chats keep working');
    await user.click(within(dialog).getByRole('button', { name: 'Cancel' }));
    expect(screen.queryByRole('dialog')).not.toBeInTheDocument();
    expect(setPostHidden).not.toHaveBeenCalled();

    await user.click(screen.getByRole('button', { name: 'Hide post' }));
    dialog = screen.getByRole('dialog');
    await user.click(within(dialog).getByRole('button', { name: 'Hide post' }));
    await waitFor(() => expect(setPostHidden).toHaveBeenCalledWith('post-1', true));
    expect(await screen.findByText('Hidden by moderation')).toBeInTheDocument();
    expect(screen.getByRole('button', { name: 'Restore post' })).toBeInTheDocument();

    await user.click(screen.getByRole('button', { name: 'Restore post' }));
    dialog = screen.getByRole('dialog');
    await user.click(within(dialog).getByRole('button', { name: 'Restore post' }));
    await waitFor(() => expect(setPostHidden).toHaveBeenLastCalledWith('post-1', false));
    expect(await screen.findByText('Visible')).toBeInTheDocument();
    expect(setPostHidden).toHaveBeenCalledTimes(2);
  });

  it('shows pending state and resolves a cycle after confirmation', async () => {
    const user = userEvent.setup();
    let finishAction!: () => void;
    resolveCycle.mockReturnValueOnce(
      new Promise((resolve) => {
        finishAction = resolve;
      }),
    );
    getCycles.mockResolvedValueOnce({ rows: [postCycle, messageCycle], nextCursor: null });
    getCycles.mockResolvedValueOnce({ rows: [postCycle], nextCursor: null });

    render(<ModerationPage />);
    await screen.findByText('Report inbox');
    await user.click(screen.getByRole('button', { name: /Message report/i }));
    await user.click(screen.getByRole('button', { name: 'Dismiss reports' }));
    const dialog = screen.getByRole('dialog');
    expect(within(dialog).getByText('Dismiss report cycle?')).toBeInTheDocument();
    await user.click(within(dialog).getByRole('button', { name: 'Dismiss reports' }));

    await waitFor(() => expect(resolveCycle).toHaveBeenCalledWith('cycle-message', 'dismissed'));
    expect(within(dialog).getByRole('button', { name: 'Working…' })).toBeDisabled();
    finishAction();
    await waitFor(() => expect(screen.queryByRole('dialog')).not.toBeInTheDocument());
    await waitFor(() =>
      expect(screen.queryByRole('button', { name: /Message report/i })).not.toBeInTheDocument(),
    );
    expect(screen.getByRole('button', { name: /Post report/i })).toBeInTheDocument();
  });

  it('keeps the confirm dialog open with inline error when an action fails', async () => {
    const user = userEvent.setup();
    getCycles.mockResolvedValue({ rows: [postCycle], nextCursor: null });
    setPostHidden.mockRejectedValueOnce(new Error('network'));

    render(<ModerationPage />);
    await screen.findByText('Report inbox');
    await user.click(screen.getByRole('button', { name: /Post report/i }));
    await user.click(screen.getByRole('button', { name: 'Hide post' }));
    const dialog = screen.getByRole('dialog');
    await user.click(within(dialog).getByRole('button', { name: 'Hide post' }));

    expect(await within(dialog).findByRole('alert')).toHaveTextContent(
      'The moderation action failed. Try again.',
    );
    expect(screen.getByText('Reported post body')).toBeInTheDocument();
    expect(screen.getByRole('dialog')).toBeInTheDocument();
  });

  it('confirms account suspend/lift/ban/unban transitions and refreshes standing', async () => {
    const user = userEvent.setup();
    let standing: ModerationReportCycle['target_standing'] = 'active';
    const cycleFor = (): ModerationReportCycle => ({
      ...postCycle,
      target_kind: 'post',
      target_standing: standing,
      target_suspended_until: standing === 'suspended' ? '2027-01-10T10:00:00Z' : null,
      post: postCycle.post!,
      message: null,
    });
    getCycles.mockImplementation(async () => ({ rows: [cycleFor()], nextCursor: null }));
    suspendUser.mockImplementation(async () => {
      standing = 'suspended';
    });
    liftSuspension.mockImplementation(async () => {
      standing = 'active';
    });
    banUser.mockImplementation(async () => {
      standing = 'banned';
    });
    unbanUser.mockImplementation(async () => {
      standing = 'active';
    });

    render(<ModerationPage />);
    await screen.findByText('Report inbox');
    await user.click(screen.getByRole('button', { name: /Post report/i }));

    await user.click(screen.getByRole('button', { name: 'Suspend account' }));
    let dialog = screen.getByRole('dialog');
    expect(within(dialog).getByLabelText('Suspension length')).toHaveValue('1');
    await user.selectOptions(within(dialog).getByLabelText('Suspension length'), '7');
    await user.click(within(dialog).getByRole('button', { name: 'Suspend account' }));
    await waitFor(() => expect(suspendUser).toHaveBeenCalledWith('user-1', 7));
    expect(await screen.findByRole('button', { name: 'Lift suspension' })).toBeInTheDocument();

    await user.click(screen.getByRole('button', { name: 'Lift suspension' }));
    dialog = screen.getByRole('dialog');
    await user.click(within(dialog).getByRole('button', { name: 'Lift suspension' }));
    await waitFor(() => expect(liftSuspension).toHaveBeenCalledWith('user-1'));
    expect(await screen.findByRole('button', { name: 'Suspend account' })).toBeInTheDocument();

    await user.click(screen.getByRole('button', { name: 'Ban account' }));
    dialog = screen.getByRole('dialog');
    await user.click(within(dialog).getByRole('button', { name: 'Ban account' }));
    await waitFor(() => expect(banUser).toHaveBeenCalledWith('user-1'));
    expect(await screen.findByRole('button', { name: 'Unban account' })).toBeInTheDocument();

    await user.click(screen.getByRole('button', { name: 'Unban account' }));
    dialog = screen.getByRole('dialog');
    await user.click(within(dialog).getByRole('button', { name: 'Unban account' }));
    await waitFor(() => expect(unbanUser).toHaveBeenCalledWith('user-1'));
    expect(await screen.findByRole('button', { name: 'Suspend account' })).toBeInTheDocument();
  });

  it('shows account-specific inline errors', async () => {
    const user = userEvent.setup();
    getCycles.mockResolvedValue({ rows: [postCycle], nextCursor: null });
    suspendUser.mockRejectedValueOnce(new Error('user_not_report_linked'));

    render(<ModerationPage />);
    await screen.findByText('Report inbox');
    await user.click(screen.getByRole('button', { name: /Post report/i }));
    await user.click(screen.getByRole('button', { name: 'Suspend account' }));
    const dialog = screen.getByRole('dialog');
    await user.click(within(dialog).getByRole('button', { name: 'Suspend account' }));

    expect(await within(dialog).findByRole('alert')).toHaveTextContent(
      'This account is no longer linked to a report cycle.',
    );
  });

  it('switches to NotFound when an action is denied', async () => {
    const user = userEvent.setup();
    getCycles.mockResolvedValueOnce({ rows: [postCycle], nextCursor: null });
    resolveCycle.mockRejectedValueOnce(new ApiError('moderator_access_denied'));

    render(<ModerationPage />);
    await screen.findByText('Report inbox');
    await user.click(screen.getByRole('button', { name: /Post report/i }));
    await user.click(screen.getByRole('button', { name: 'Mark actioned' }));
    const dialog = screen.getByRole('dialog');
    await user.click(within(dialog).getByRole('button', { name: 'Mark actioned' }));

    expect(await screen.findByTestId('not-found')).toBeInTheDocument();
    expect(screen.queryByText('Reported post body')).not.toBeInTheDocument();
  });
});
