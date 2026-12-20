// Source of diagram.js (scripts/build-diagram.sh turns it into Sources/CoreaderMobile/Diagram/diagram.js). Same renderer and the same safety
// limits as the web app's MermaidBlock.tsx: Pele draws, DOMPurify cleans, no links, no images.
import { mount } from 'pele';
import DOMPurify from 'dompurify';

const SOURCE_LIMIT = 50000;
const SVG_OUTPUT_LIMIT = 1000000;
const EDGE_LIMIT = 500;

const host = document.getElementById('d');
const post = (message) => window.webkit.messageHandlers.diagram.postMessage(message);
let mounted;

new ResizeObserver(() => post({ kind: 'size', height: Math.ceil(host.getBoundingClientRect().height) })).observe(host);

// `theme` maps Pele variable names (bg, fg, muted, ...) to colours; the app owns them.
window.renderDiagram = (source, theme, interactive) => {
  mounted?.destroy();
  host.replaceChildren();
  for (const [name, value] of Object.entries(theme)) host.style.setProperty(`--pele-${name}`, value);
  try {
    mounted = mount(host, String(source).trim(), {
      links: false,
      images: false,
      limit: SOURCE_LIMIT,
      outputLimit: SVG_OUTPUT_LIMIT,
      maxEdges: EDGE_LIMIT,
      zoom: interactive ? 'auto' : false,
      sanitize: (svg) => DOMPurify.sanitize(svg, {
        USE_PROFILES: { svg: true, svgFilters: true },
        FORBID_TAGS: ['foreignObject', 'image', 'a'],
        RETURN_DOM_FRAGMENT: true,
      }),
      onRender: () => post({ kind: 'rendered' }),
      onError: (reason) => post({ kind: 'failed', reason: String(reason?.message ?? reason) }),
    });
  } catch (reason) {
    post({ kind: 'failed', reason: String(reason?.message ?? reason) });
  }
};
post({ kind: 'ready' });
