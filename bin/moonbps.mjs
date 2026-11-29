import * as fs from "node:fs";
import path from "node:path";
import { fileURLToPath } from "node:url";

const defaultBlockBytes = 64 * 1024;
const maxBlockBytes = 16 * 1024 * 1024;
const plannerInputLimit = 64 * 1024 * 1024;
const metadataLimit = 1024 * 1024;
const bindingUrl = new URL("../_build/js/release/build/cmd/node/node.js", import.meta.url);

const usage = [
  "moonbps inspect PATCH",
  "moonbps apply PATCH SOURCE DEST [--block-size BYTES]",
  "moonbps create SOURCE TARGET PATCH [--metadata FILE]",
].join("\n");

function commandLine(argv) {
  const [operation, ...args] = argv;
  if (operation === undefined || operation === "--help" || operation === "-h") {
    return { operation: "help" };
  }
  if (operation === "inspect" && args.length === 1) {
    return { operation, patch: args[0] };
  }
  if (operation === "apply" && (args.length === 3 || args.length === 5)) {
    const [patch, source, destination, flag, value] = args;
    let blockBytes = defaultBlockBytes;
    if (flag !== undefined) {
      if (flag !== "--block-size" || !/^[0-9]+$/.test(value)) {
        throw new Error("expected --block-size followed by an integer");
      }
      blockBytes = Number(value);
      if (!Number.isSafeInteger(blockBytes) || blockBytes < 1 || blockBytes > maxBlockBytes) {
        throw new Error("block size must be in 1.." + maxBlockBytes);
      }
    }
    return { operation, patch, source, destination, blockBytes };
  }
  if (operation === "create" && (args.length === 3 || args.length === 5)) {
    const [source, target, destination, flag, metadata] = args;
    if (flag !== undefined && flag !== "--metadata") {
      throw new Error("expected --metadata followed by a file path");
    }
    return { operation, source, target, destination, metadata };
  }
  throw new Error("invalid command\n" + usage);
}

function readExact(fd, offset, count) {
  const result = Buffer.allocUnsafe(count);
  let done = 0;
  while (done < count) {
    const read = fs.readSync(fd, result, done, count - done, offset + BigInt(done));
    if (read === 0) {
      throw new Error("unexpected end of input at byte " + (offset + BigInt(done)));
    }
    done += read;
  }
  return result;
}

function writeExact(fd, offset, bytes) {
  let done = 0;
  while (done < bytes.length) {
    const written = fs.writeSync(fd, bytes, done, bytes.length - done, offset + done);
    if (written === 0) {
      throw new Error("staged write made no progress");
    }
    done += written;
  }
}

function withInput(filename, consume) {
  const flags = fs.constants.O_RDONLY | (fs.constants.O_NONBLOCK ?? 0);
  const fd = fs.openSync(filename, flags);
  try {
    const initial = fs.fstatSync(fd, { bigint: true });
    if (!initial.isFile()) {
      throw new Error("expected a regular file: " + filename);
    }
    function unchanged() {
      const current = fs.fstatSync(fd, { bigint: true });
      if (current.size !== initial.size || current.mtimeNs !== initial.mtimeNs ||
          current.ctimeNs !== initial.ctimeNs) {
        throw new Error("input file changed while reading: " + filename);
      }
    }
    return consume({ fd, size: initial.size, unchanged });
  } finally {
    fs.closeSync(fd);
  }
}

function readBounded(filename, maxBytes) {
  return withInput(filename, ({ fd, size, unchanged }) => {
    if (size > BigInt(maxBytes)) {
      throw new Error("input exceeds " + maxBytes + " bytes: " + filename);
    }
    const bytes = readExact(fd, 0n, Number(size));
    unchanged();
    return bytes;
  });
}

function withStagedOutput(filename, build) {
  const destination = path.resolve(filename);
  const tempDir = fs.mkdtempSync(path.join(path.dirname(destination), ".moonbps-"));
  const staged = path.join(tempDir, "data");
  let fd;
  try {
    fd = fs.openSync(staged, "wx+");
    build(fd);
    fs.fsyncSync(fd);
    fs.closeSync(fd);
    fd = undefined;
    // Link a finished file into place. This does not replace existing paths.
    fs.linkSync(staged, destination);
  } finally {
    try {
      if (fd !== undefined) {
        fs.closeSync(fd);
      }
    } finally {
      try {
        if (fs.existsSync(staged)) {
          fs.unlinkSync(staged);
        }
      } finally {
        fs.rmdirSync(tempDir);
      }
    }
  }
}

function applyFile(binding, { patch: patchPath, source, destination, blockBytes }) {
  withInput(patchPath, (patch) => {
    withInput(source, (base) => {
      withStagedOutput(destination, (targetFd) => {
        let written = 0;
        const callbacks = {
          readPatch(at, length) {
            return readExact(patch.fd, BigInt(at), length);
          },
          readSource(at, length) {
            return readExact(base.fd, BigInt(at), length);
          },
          readTarget(at, length) {
            const offset = BigInt(at);
            if (offset + BigInt(length) > BigInt(written)) {
              throw new Error("target history read exceeds staged output");
            }
            return readExact(targetFd, offset, length);
          },
          append(bytes) {
            writeExact(targetFd, written, bytes);
            written += bytes.length;
          },
        };
        binding.apply_patch(callbacks, patch.size.toString(), base.size.toString(), blockBytes);
        patch.unchanged();
        base.unchanged();
      });
    });
  });
}

async function main(argv) {
  const options = commandLine(argv);
  if (options.operation === "help") {
    console.log(usage);
    return;
  }
  if (!fs.existsSync(fileURLToPath(bindingUrl))) {
    throw new Error("build the MoonBit binding with moon build --target js --release");
  }
  const binding = await import(bindingUrl);
  switch (options.operation) {
    case "inspect": {
      const report = withInput(options.patch, (patch) => {
        const callbacks = { readPatch: (at, length) => readExact(patch.fd, BigInt(at), length) };
        const json = binding.inspect_patch(callbacks, patch.size.toString());
        patch.unchanged();
        return JSON.parse(json);
      });
      console.log(JSON.stringify(report, null, 2));
      break;
    }
    case "apply":
      applyFile(binding, options);
      break;
    case "create": {
      const source = readBounded(options.source, plannerInputLimit);
      const target = readBounded(options.target, plannerInputLimit);
      const metadata = options.metadata === undefined
        ? Buffer.alloc(0) : readBounded(options.metadata, metadataLimit);
      const patch = binding.make_patch(source, target, metadata);
      withStagedOutput(options.destination, fd => writeExact(fd, 0, patch));
      break;
    }
  }
}

main(process.argv.slice(2)).catch((error) => {
  console.error("moonbps: " + error.message);
  process.exitCode = 1;
});
