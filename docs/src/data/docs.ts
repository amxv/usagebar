export const siteConfig = {
  name: 'usagebar',
  strapline: 'Claude Code limits in your menu bar',
  description:
    'A tiny native macOS menu bar app that shows how much of your Claude Code plan is left, using the login Claude Code already has.',
  repoUrl: 'https://github.com/amxv/usagebar',
  logoHref: '/favicon.svg',
  accentColor: '#1d7a43',
  accentColorDark: '#5ee08f'
} as const;

export const release = {
  version: '0.1.1',
  installCommand: 'curl -fsSL https://raw.githubusercontent.com/amxv/usagebar/main/install.sh | bash',
  releasesUrl: 'https://github.com/amxv/usagebar/releases'
} as const;

export const docCategories = ['Get started', 'How it works', 'Reference'] as const;

export const primaryNav = [
  { href: '/docs', label: 'Docs' },
  { href: '/docs/freshness', label: 'How it works' },
  { href: siteConfig.repoUrl, label: 'GitHub', external: true }
];
