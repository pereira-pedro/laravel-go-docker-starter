import inertia from '@inertiajs/vite';
import tailwindcss from '@tailwindcss/vite';
import { wgslVitePlugin } from '@vgpu/wgsl/loader-vite';
import react from '@vitejs/plugin-react';
import laravel from 'laravel-vite-plugin';
import { defineConfig, lazyPlugins } from 'vite-plus';

// Docker: the dev server listens on every interface (VITE_HOST=0.0.0.0) on a fixed, configurable
// port that is published unchanged, and tells the browser on the host to reach it as VITE_HMR_HOST.
// Outside Docker none of these variables is set and Vite behaves as before.
const env = process.env;

export default defineConfig({
    lint: {
        ignorePatterns: ['public/**', 'bootstrap/ssr/**', 'storage/**'],
        options: { denyWarnings: true, typeAware: true, typeCheck: true },
    },
    fmt: {
        printWidth: 120,
        tabWidth: 4,
        singleQuote: true,
        ignorePatterns: ['**/*.md', 'resources/views/**', 'docker-compose*.yml'],
    },
    plugins: lazyPlugins(() => [
        laravel({
            input: ['resources/css/app.css', 'resources/js/app.tsx'],
            refresh: false,
            detectTls: false,
        }),
        inertia(),
        react(),
        tailwindcss(),
        wgslVitePlugin(),
    ]),
    server: {
        host: env.VITE_HOST || 'localhost',
        port: Number(env.VITE_PORT) || 5173,
        strictPort: Boolean(env.VITE_HOST),
        hmr: env.VITE_HMR_HOST ? { host: env.VITE_HMR_HOST } : undefined,
        watch: {
            ignored: ['**/storage/**'],
            // Polling costs CPU: only enable it when host file changes are not seen in the container.
            usePolling: env.VITE_USE_POLLING === 'true',
            interval: Number(env.VITE_POLLING_INTERVAL) || 300,
        },
    },
});
