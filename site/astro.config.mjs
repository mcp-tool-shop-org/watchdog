// @ts-check
import { defineConfig } from 'astro/config';
import starlight from '@astrojs/starlight';
import tailwindcss from '@tailwindcss/vite';

/** @type {import('@astrojs/starlight/expressive-code').StarlightExpressiveCodeOptions['plugins'] extends (infer P)[] | undefined ? P : any} */
const focusableCodeBlocksPlugin = {
  name: 'focusable-code-blocks',
  hooks: {
    /** @param {{ codeBlock: any, renderData: { blockAst: any } }} context */
    postprocessRenderedBlock({ codeBlock, renderData }) {
      const titleMatch = typeof codeBlock.meta === 'string'
        ? codeBlock.meta.match(/title=(?:"([^"]+)"|'([^']+)'|(\S+))/)
        : null;
      const explicitTitle = titleMatch ? (titleMatch[1] || titleMatch[2] || titleMatch[3] || '').trim() : '';
      const baseLabel = explicitTitle
        || (codeBlock.language ? `Code example (${codeBlock.language})` : 'Code example');

      /** @param {any} node */
      const visit = (node) => {
        if (!node || typeof node !== 'object') return;
        if (node.type === 'element' && node.tagName === 'pre') {
          node.properties = node.properties || {};
          node.properties.tabIndex = 0;
          node.properties.role = 'region';
          if (!node.properties['aria-label'] && !node.properties.ariaLabel) {
            node.properties['aria-label'] = baseLabel;
          }
        }
        if (Array.isArray(node.children)) {
          for (const child of node.children) visit(child);
        }
      };

      visit(renderData.blockAst);
    },
  },
};

// https://astro.build/config
export default defineConfig({
  site: 'https://mcp-tool-shop-org.github.io',
  base: '/watchdog',
  integrations: [
    starlight({
      title: 'watchdog',
      description: 'Windows VRAM/RAM/temp watchdog for NVIDIA GPUs.',
      logo: { src: './src/assets/logo.png', alt: '' },
      disable404Route: true,
      social: [
        { icon: 'github', label: 'GitHub', href: 'https://github.com/mcp-tool-shop-org/watchdog' },
      ],
      sidebar: [
        { label: 'Handbook', items: [{ autogenerate: { directory: 'handbook' } }] },
      ],
      components: {
        Search: './src/components/Search.astro',
        MarkdownContent: './src/components/MarkdownContent.astro',
      },
      expressiveCode: {
        plugins: [focusableCodeBlocksPlugin],
      },
      customCss: ['./src/styles/starlight-custom.css'],
    }),
  ],
  vite: {
    plugins: [tailwindcss()],
  },
});
