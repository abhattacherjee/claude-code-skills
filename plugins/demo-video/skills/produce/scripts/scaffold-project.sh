#!/usr/bin/env bash
set -eu

usage() {
  local rc="${1:-0}"
  cat <<EOF
Usage: $(basename "$0") [OPTIONS] <project-dir>

Scaffold a new Remotion product video project from scratch.

Arguments:
  project-dir           Directory to create the project in

Options:
  --name <name>         Project name (default: derived from directory name)
  --aspect <ratio>      Aspect ratio: 9:16, 16:9, or 1:1 (default: 9:16)
  --install             Also run npm install (ask the user first). Without it the
                        files are written and nothing is installed. An existing
                        project whose package.json has a direct dependency
                        (dependencies, devDependencies, optionalDependencies,
                        peerDependencies) with a version that is not an exact
                        x.y.z is refused. Transitive packages are not checked.
                        A project with a "workspaces" key is refused too: its member
                        manifests are not checked.
  --skip-install        The default; still accepted
  -h, --help            Show this help

Examples:
  $(basename "$0") ~/dev/my-product-video
  $(basename "$0") ./videos/launch-reel --aspect 16:9
  $(basename "$0") /tmp/quick-demo --name "My Product Demo"

EOF
  exit "$rc"
}

PROJECT_DIR=""
PROJECT_NAME=""
ASPECT="9:16"
INSTALL=false
SKIP_FLAG=false

while [[ $# -gt 0 ]]; do
  case "$1" in
    --name|--aspect)
      if [[ $# -lt 2 ]]; then
        echo "Option $1 needs a value" >&2
        exit 2
      fi ;;
  esac
  case "$1" in
    --name) PROJECT_NAME="$2"; shift 2 ;;
    --aspect) ASPECT="$2"; shift 2 ;;
    --install) INSTALL=true; shift ;;
    --skip-install) SKIP_FLAG=true; shift ;;
    -h|--help) usage 0 ;;
    -*) echo "Unknown option: $1" >&2; exit 2 ;;
    *) PROJECT_DIR="$1"; shift ;;
  esac
done

if $INSTALL && $SKIP_FLAG; then
  echo "Use --install or --skip-install, not both" >&2
  exit 2
fi

if [[ -z "$PROJECT_DIR" ]]; then
  echo "Error: project directory is required" >&2
  usage 2 >&2
fi

# Derive project name from directory
if [[ -z "$PROJECT_NAME" ]]; then
  PROJECT_NAME=$(basename -- "$PROJECT_DIR")
fi

# Set dimensions from aspect ratio
case "$ASPECT" in
  9:16) WIDTH=1080; HEIGHT=1920 ;;
  16:9) WIDTH=1920; HEIGHT=1080 ;;
  1:1)  WIDTH=1080; HEIGHT=1080 ;;
  *) echo "Unknown aspect ratio: $ASPECT (use 9:16, 16:9, or 1:1)" >&2; exit 2 ;;
esac

echo "Scaffolding Remotion project: $PROJECT_NAME"
echo "  Directory: $PROJECT_DIR"
echo "  Aspect: $ASPECT (${WIDTH}x${HEIGHT})"
echo ""

# npm install, in the current directory. A failed install fails the script.
# package.json pins every direct dependency to an exact version.
install_deps() {
  echo "Installing dependencies..."
  # Keep the output so a failed install is not hidden by the pipe to tail.
  NPM_OUT=$(npm install --no-audit --no-fund 2>&1) || {
    printf '%s\n' "$NPM_OUT" | tail -n 5 >&2
    echo "Error: npm install failed in $PROJECT_DIR" >&2
    echo "Run this script again to retry the install." >&2
    exit 1
  }
  printf '%s\n' "$NPM_OUT" | tail -n 3
}

# Without --install: say what would be installed and how to install it after a yes.
install_note() {
  echo "Would install: the npm packages pinned in $PROJECT_DIR/package.json (npm install)"
  echo "Ask the user, then run again with --install."
}

# floating_specs <package.json>: print "name@spec" for every direct dependency (dependencies,
# devDependencies, optionalDependencies, peerDependencies) whose version is not an exact x.y.z
# (latest, ^1.2.3, ~1.2.3, a range, a tag, a URL). It does not look at transitive packages, which
# the lockfile governs. Fails when the file cannot be read or parsed, or a block is not an object,
# so a manifest that cannot be checked is never called pinned.
floating_specs() {
  node -e '
const fs = require("fs");
let pkg;
try { pkg = JSON.parse(fs.readFileSync(process.argv[1], "utf8")); } catch (e) { process.exit(2); }
if (pkg === null || typeof pkg !== "object") process.exit(2);
for (const key of ["dependencies", "devDependencies", "optionalDependencies", "peerDependencies"]) {
  const deps = pkg[key];
  if (deps === undefined) continue;
  if (deps === null || typeof deps !== "object" || Array.isArray(deps)) process.exit(2);
  for (const [name, spec] of Object.entries(deps)) {
    if (!/^[0-9]+\.[0-9]+\.[0-9]+$/.test(String(spec))) console.log(name + "@" + spec);
  }
}
' -- "$1"
}

# has_workspaces <package.json>: succeeds when the manifest has a "workspaces" key. Such a root
# installs its member packages too, and their manifests are not checked here.
has_workspaces() {
  node -e '
const fs = require("fs");
const pkg = JSON.parse(fs.readFileSync(process.argv[1], "utf8"));
process.exit(pkg !== null && typeof pkg === "object" && Object.prototype.hasOwnProperty.call(pkg, "workspaces") ? 0 : 1);
' -- "$1"
}
WORKSPACES_MSG="this project uses npm workspaces; its member manifests are not checked. Pin them and run npm install yourself."

# An existing project keeps its files. With --install the install still runs, so a rerun
# after a failed install finishes it. npm install is quick when nothing changed.
if [[ -d "$PROJECT_DIR" ]] && [[ -f "$PROJECT_DIR/remotion.config.ts" ]]; then
  echo "Remotion project already exists at $PROJECT_DIR"
  echo "Skipping scaffold — using existing project."
  # An old scaffold may hold floating versions (latest, ^x.y.z). Check before anything installs.
  CHECK_WHY=""
  FLOATING=""
  if ! command -v node >/dev/null 2>&1; then
    CHECK_WHY="node is not installed"
  elif ! FLOATING="$(floating_specs "$PROJECT_DIR/package.json" 2>/dev/null)"; then
    CHECK_WHY="$PROJECT_DIR/package.json could not be read as JSON"
  fi
  WORKSPACES=false
  if [[ -z "$CHECK_WHY" ]] && has_workspaces "$PROJECT_DIR/package.json" 2>/dev/null; then
    WORKSPACES=true
  fi
  if $INSTALL; then
    if [[ -n "$CHECK_WHY" ]]; then
      echo "Error: cannot check that the dependency versions are exact ($CHECK_WHY). Nothing was installed." >&2
      exit 1
    fi
    if $WORKSPACES; then
      echo "Error: $WORKSPACES_MSG Nothing was installed." >&2
      exit 1
    fi
    if [[ -n "$FLOATING" ]]; then
      echo "Error: these dependencies in $PROJECT_DIR/package.json float (they are not an exact x.y.z version), so npm install would fetch whatever is newest. Nothing was installed:" >&2
      printf '%s\n' "$FLOATING" | sed 's/^/  /' >&2
      echo "Set each to an exact version in package.json, then run again with --install." >&2
      case "$FLOATING" in
        *lucide-react@*) echo "For an old scaffold: \"lucide-react\": \"1.72.0\"" >&2 ;;
      esac
      exit 1
    fi
    cd "$PROJECT_DIR"
    install_deps
  elif [[ -n "$CHECK_WHY" ]]; then
    echo "Would install: the npm packages in $PROJECT_DIR/package.json (npm install)"
    echo "Note: the versions were not checked ($CHECK_WHY)."
    echo "Ask the user, then run again with --install."
  elif $WORKSPACES; then
    echo "Would install: nothing. --install refuses this project."
    echo "Note: $WORKSPACES_MSG"
    if [[ -n "$FLOATING" ]]; then
      echo "Note: these root dependencies also float (they are not an exact x.y.z version):"
      printf '%s\n' "$FLOATING" | sed 's/^/  /'
    fi
  elif [[ -n "$FLOATING" ]]; then
    echo "Would install: the npm packages in $PROJECT_DIR/package.json (npm install)"
    echo "Note: these dependencies float (they are not an exact x.y.z version), so --install would refuse them until each is set to an exact version:"
    printf '%s\n' "$FLOATING" | sed 's/^/  /'
    case "$FLOATING" in
      *lucide-react@*) echo "For an old scaffold: \"lucide-react\": \"1.72.0\"" ;;
    esac
    echo "Ask the user, then run again with --install."
  else
    install_note
  fi
  exit 0
fi

if ! command -v node >/dev/null 2>&1; then
  echo "Error: node is required (https://nodejs.org)." >&2
  exit 1
fi

mkdir -p -- "$PROJECT_DIR"
cd -- "$PROJECT_DIR"

# Appending to a linked .gitignore would write its target, and Git ignores a
# linked .gitignore. Refuse before anything is written.
if [[ -L .gitignore ]]; then
  echo "Error: $PROJECT_DIR/.gitignore is a symlink; refusing to write through it" >&2
  exit 1
fi

# The name goes into JSON. The `--` keeps a name like "--version" from being read as a node option. JSON.stringify escapes quotes, backslashes and control characters.
JSON_NAME=$(node -e 'process.stdout.write(JSON.stringify(process.argv[1]))' -- "$PROJECT_NAME")
cat > package.json <<PJSON
{
  "name": $JSON_NAME,
  "version": "1.0.0",
  "description": "Product video generated by the demo-video:produce skill",
  "private": true,
  "license": "UNLICENSED",
  "dependencies": {
    "@remotion/cli": "4.0.435",
    "@remotion/tailwind-v4": "4.0.435",
    "lucide-react": "1.72.0",
    "react": "19.2.3",
    "react-dom": "19.2.3",
    "remotion": "4.0.435",
    "tailwindcss": "4.0.0"
  },
  "devDependencies": {
    "@remotion/eslint-config-flat": "4.0.435",
    "@types/react": "19.2.7",
    "@types/web": "0.0.166",
    "eslint": "9.19.0",
    "prettier": "3.8.1",
    "typescript": "5.9.3"
  },
  "scripts": {
    "dev": "remotion studio",
    "build": "remotion bundle",
    "render": "remotion render",
    "lint": "eslint src && tsc"
  },
  "sideEffects": ["*.css"]
}
PJSON

# remotion.config.ts
cat > remotion.config.ts <<'CONFIG'
import { Config } from "@remotion/cli/config";
import { enableTailwind } from '@remotion/tailwind-v4';

Config.setVideoImageFormat("jpeg");
Config.setOverwriteOutput(true);
Config.overrideWebpackConfig(enableTailwind);
CONFIG

# tsconfig.json
cat > tsconfig.json <<'TSCONFIG'
{
  "compilerOptions": {
    "target": "ES2022",
    "module": "ES2022",
    "jsx": "react-jsx",
    "strict": true,
    "moduleResolution": "bundler",
    "esModuleInterop": true,
    "skipLibCheck": true,
    "forceConsistentCasingInFileNames": true,
    "noEmit": true
  },
  "include": ["src"]
}
TSCONFIG

# eslint.config.mjs
cat > eslint.config.mjs <<'ESLINT'
import { remotionFlatConfig } from "@remotion/eslint-config-flat";
export default remotionFlatConfig;
ESLINT

# Source files
mkdir -p src/scenes public/screenshots public/audio

# Keep any existing entries and start these patterns on a new line.
[[ ! -s .gitignore ]] || printf '\n' >> .gitignore
cat >> .gitignore <<'GITIGNORE'
node_modules/
out/
public/screenshots/
public/audio/
.env*
GITIGNORE

# index.css with Google Fonts
cat > src/index.css <<'CSS'
@import "tailwindcss";
/* Add your brand fonts here, e.g.:
@import url('https://fonts.googleapis.com/css2?family=Inter:wght@400;500;600;700&family=Playfair+Display:wght@400;700&family=Source+Serif+4:wght@400;600&display=swap');
*/
CSS

# index.ts
cat > src/index.ts <<'INDEX'
import { registerRoot } from "remotion";
import { RemotionRoot } from "./Root";

registerRoot(RemotionRoot);
INDEX

# Root.tsx
cat > src/Root.tsx <<ROOT
import "./index.css";
import { Composition } from "remotion";
import { MyComposition } from "./Composition";

export const RemotionRoot: React.FC = () => {
  return (
    <>
      <Composition
        id="ProductVideo"
        component={MyComposition}
        durationInFrames={900}
        fps={30}
        width={${WIDTH}}
        height={${HEIGHT}}
      />
    </>
  );
};
ROOT

# Composition.tsx (placeholder)
cat > src/Composition.tsx <<'COMP'
import { AbsoluteFill } from "remotion";

export const MyComposition: React.FC = () => {
  return (
    <AbsoluteFill className="bg-[#111827] flex items-center justify-center">
      <h1 className="text-white text-4xl" style={{ fontFamily: "Inter, sans-serif" }}>
        Product Video
      </h1>
    </AbsoluteFill>
  );
};
COMP

# Install dependencies
if $INSTALL; then
  install_deps
else
  echo ""
  install_note
fi

echo ""
echo "✓ Project scaffolded at $PROJECT_DIR"
echo ""
echo "Next steps:"
echo "  cd $PROJECT_DIR"
echo "  npm run dev          # Start Remotion studio"
echo ""
