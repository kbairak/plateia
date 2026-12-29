import { expect, test } from '@playwright/test';
import { assertLocalSupabase, completeOnboarding, createConfirmedUser, signIn } from './helpers/auth';

test.beforeAll(() => assertLocalSupabase());

test('the + button opens the composer, and My posts stays highlighted', async ({ page }) => {
  const email = await createConfirmedUser('nav-post');
  await signIn(page, email);
  await completeOnboarding(page, 'nina', 'Exarchia');

  const myPostsTab = page.getByRole('link', { name: 'My posts' });
  const newPost = page.getByRole('button', { name: 'New post', exact: true });

  // On the deck the tab is not highlighted, and + is available.
  await expect(myPostsTab).not.toHaveClass(/text-teal-700/);
  await expect(newPost).toBeVisible();

  // + is the way into the composer, and the section is highlighted there too.
  await newPost.click();
  await expect(page).toHaveURL(/\/post$/);
  await expect(myPostsTab).toHaveClass(/text-teal-700/);
  await expect(newPost).toHaveCount(0); // hidden while already composing

  // The composer's own link goes back to the list, still highlighted.
  await page.getByRole('button', { name: /My posts/ }).click();
  await expect(page).toHaveURL(/posts\/mine/);
  await expect(myPostsTab).toHaveClass(/text-teal-700/);

  // …and the list can start a new post again.
  await expect(newPost).toBeVisible();
  await page.getByRole('button', { name: 'New post ›', exact: true }).click();
  await expect(page).toHaveURL(/\/post$/);
});

test('ttl is required before publishing', async ({ page }) => {
  const email = await createConfirmedUser('nav-ttl');
  await signIn(page, email);
  await completeOnboarding(page, 'nina', 'Exarchia');

  await page.getByRole('button', { name: 'New post', exact: true }).click();
  await page.getByPlaceholder('What do you need, or what can you offer?').fill('Required TTL note');
  await page.getByRole('button', { name: 'Publish note' }).click();
  await expect(page.getByText('Choose how long your post should live.')).toBeVisible();
  await expect(page).toHaveURL(/\/post$/);

  await page.getByRole('button', { name: '1d', exact: true }).click();
  await page.getByRole('button', { name: 'Publish note' }).click();
  await expect(page).toHaveURL(/posts\/mine/);
});

test('the My posts tab opens the list and highlights itself', async ({ page }) => {
  const email = await createConfirmedUser('nav-myposts');
  await signIn(page, email);
  await completeOnboarding(page, 'nina', 'Exarchia');

  const myPostsTab = page.getByRole('link', { name: 'My posts' });
  await myPostsTab.click();

  await expect(page).toHaveURL(/posts\/mine/);
  await expect(myPostsTab).toHaveClass(/text-teal-700/);
});
