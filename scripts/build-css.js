#!/usr/bin/env node

const fs = require('fs');
const path = require('path');
const postcss = require('postcss');
const autoprefixer = require('autoprefixer');
const cssnano = require('cssnano');
const { glob } = require('glob');
const { ROOT_DIR, ENABLE_SOURCE_MAPS, OUTPUT_DIRS, ASSETS_DIR } = require('./build-config');

// Ensure all output directories exist
OUTPUT_DIRS.forEach(output => {
  if (!fs.existsSync(output.css)) {
    fs.mkdirSync(output.css, { recursive: true });
  }
});

async function buildCSS() {

  try {
    // CSS bundling order. The foundation reset must come first and the
    // foundation utilities last, so utilities win over component rules.
    const cssOrder = [
      // Foundation reset
      path.join(ASSETS_DIR, 'rails_pulse/foundation/reset.css'),
      // Foundation variables
      path.join(ASSETS_DIR, 'rails_pulse/foundation/colors.css'),
      path.join(ASSETS_DIR, 'rails_pulse/foundation/sizes.css'),
      path.join(ASSETS_DIR, 'rails_pulse/foundation/borders.css'),
      path.join(ASSETS_DIR, 'rails_pulse/foundation/effects.css'),
      path.join(ASSETS_DIR, 'rails_pulse/foundation/typography.css'),
      path.join(ASSETS_DIR, 'rails_pulse/foundation/animations.css'),
      path.join(ASSETS_DIR, 'rails_pulse/foundation/transforms.css'),
      path.join(ASSETS_DIR, 'rails_pulse/foundation/transitions.css'),
      path.join(ASSETS_DIR, 'rails_pulse/foundation/filters.css'),
      // Flatpickr CSS
      'vendor/flatpickr.css',
      // Rails Pulse Components
      ...glob.sync(path.join(ASSETS_DIR, 'rails_pulse/components/*.css')).sort(),
      // Theme: tokens and shell first, then the pages built on them, then skins
      path.join(ASSETS_DIR, 'rails_pulse/theme/layout.css'),
      path.join(ASSETS_DIR, 'rails_pulse/theme/dashboard.css'),
      path.join(ASSETS_DIR, 'rails_pulse/theme/tui.css'),
      // Rails Pulse Application CSS
      path.join(ASSETS_DIR, 'rails_pulse/application.css'),
      // Foundation utilities
      path.join(ASSETS_DIR, 'rails_pulse/foundation/utilities.css')
    ];

    // Collect CSS content
    let cssContent = '';
    const sourceMapSources = [];

    for (const cssFile of cssOrder) {
      const fullPath = path.isAbsolute(cssFile) ? cssFile : path.join(ROOT_DIR, cssFile);
      
      if (fs.existsSync(fullPath)) {
        const content = fs.readFileSync(fullPath, 'utf8');
        cssContent += `\n/* ${path.relative(ROOT_DIR, fullPath)} */\n${content}\n`;
        sourceMapSources.push(path.relative(ROOT_DIR, fullPath));
      } else {
        console.warn(`⚠️  CSS file not found: ${fullPath}`);
      }
    }

    // Process with PostCSS
    const postcssPlugins = [
      autoprefixer()
    ];

    // Add minification in production
    if (!ENABLE_SOURCE_MAPS) {
      postcssPlugins.push(cssnano({
        preset: 'default'
      }));
    }

    const result = await postcss(postcssPlugins).process(cssContent, {
      from: 'rails-pulse.css',
      to: 'rails-pulse.css',
      map: ENABLE_SOURCE_MAPS ? {
        inline: false,
        sourcesContent: true
      } : false
    });

    // Write CSS file to all output directories
    OUTPUT_DIRS.forEach(output => {
      const outputPath = path.join(output.css, 'rails-pulse.css');
      fs.writeFileSync(outputPath, result.css);

      // Write source map if enabled
      if (ENABLE_SOURCE_MAPS && result.map) {
        const mapPath = path.join(output.css, 'rails-pulse.css.map');
        fs.writeFileSync(mapPath, result.map.toString());
      }

      const stats = fs.statSync(outputPath);
      console.log(`✅ CSS → ${output.name}: ${path.relative(ROOT_DIR, outputPath)} (${(stats.size / 1024).toFixed(1)}KB)`);
    });

  } catch (error) {
    console.error('❌ CSS build failed:', error);
    throw error;
  }
}

// Run if called directly
if (require.main === module) {
  buildCSS().catch((error) => {
    console.error('CSS build failed:', error);
    process.exit(1);
  });
}

module.exports = buildCSS;