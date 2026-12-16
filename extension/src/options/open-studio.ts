// Options page: the settings live in the Mac app. This button asks the browser to open the
// app's Extension & Settings tab through the xrep:// link that XRep Studio registers.

export const STUDIO_SETTINGS_URL = 'xrep://settings';

document.getElementById('openStudioBtn')?.addEventListener('click', () => {
  window.location.href = STUDIO_SETTINGS_URL;
});
