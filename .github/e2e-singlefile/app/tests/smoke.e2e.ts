import { test } from '@e2e-dev/web';
import { expect } from 'e2e';

test('clicks the embedded page button and sees the status change', async ({ screen }) => {
  await screen.navigate('/');
  const deploy = screen.getByRole('button', 'Deploy');
  await deploy.tap();
  await expect(screen.getByTestId('status')).toHaveText('deployed');
});
