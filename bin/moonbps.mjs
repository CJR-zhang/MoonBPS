import * as fs from "node:fs";
import path from "node:path";
import { fileURLToPath } from "node:url";

const defaultBlockBytes = 64 * 1024;
const maxBlockBytes = 16 * 1024 * 1024;
const patchLimit = 64 * 1024 * 1024;
const plannerInputLimit = 64 * 1024 * 1024;
const metadataLimit = 1024 * 1024;
const bindingUrl = new URL("../_build/js/release/build/cmd/node/node.js", import.meta.url);

const usage = [
  "moonbps inspect PATCH",
  "moonbps apply PATCH SOURCE DEST [--block-size BYTES]",
  "moonbps create SOURCE TARGET PATCH [--metadata FILE]",
  "moonbps create-linear SOURCE TARGET PATCH [--metadata FILE]",
  "moonbps compose FIRST SECOND PATCH",
  "moonbps preview PATCH SOURCE OFFSET LENGTH DEST",
  "moonbps route SOURCE TARGET-BYTES TARGET-CRC32 PATCH...",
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
  if ((operation === "create" || operation === "create-linear") && (args.length === 3 || args.length === 5)) {
    const [source, target, destination, flag, metadata] = args;
    if (flag !== undefined && flag !== "--metadata") {
      throw new Error("expected --metadata followed by a file path");
    }
    return { operation, source, target, destination, metadata };
  }
  if (operation === "compose" && args.length === 3) {
    const [first, second, destination] = args;
    return { operation, first, second, destination };
  }
  if (operation === "preview" && args.length === 5) {
    const [patch, source, offset, count, destination] = args;
    const length = Number(count);
    if (!/^[0-9]+$/.test(offset) || !/^[0-9]+$/.test(count) || length > 0x7fffffff) {
      throw new Error("expected decimal offset and length");
    }
    return { operation, patch, source, offset, length, destination };
  }
  if (operation === "route" && args.length >= 3) {
    const [source, targetBytes, hash, ...patches] = args;
    if (!/^[0-9]+$/.test(targetBytes) || !/^(?:0x)?[0-9a-f]{8}$/i.test(hash)) {
      throw new Error("expected the target byte length and an eight-digit CRC-32");
    }
    if (patches.length > 16384) {
      throw new Error("patch catalog budget exceeded");
    }
    const targetHash = hash.toLowerCase().replace(/^0x/, "");
    return { operation, source, targetBytes, targetHash, patches };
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

function cleanup(action, description, ignoreMissing = false) {
  try {
    action();
  } catch (error) {
    if (!ignoreMissing || error.code !== "ENOENT") {
      console.error("moonbps: warning: " + description + ": " + error.message);
    }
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
    cleanup(() => fs.closeSync(fd), "close input " + filename);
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
    const finished = fd;
    fd = undefined;
    fs.closeSync(finished);
    // Linking the finished file is the publication point.
    fs.linkSync(staged, destination);
  } finally {
    if (fd !== undefined) {
      cleanup(() => fs.closeSync(fd), "close staged output " + staged);
    }
    cleanup(() => fs.unlinkSync(staged), "remove staged file " + staged, true);
    cleanup(() => fs.rmdirSync(tempDir), "remove staging directory " + tempDir, true);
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

function inspectFile(binding, filename) {
  return withInput(filename, (patch) => {
    const callbacks = { readPatch: (at, length) => readExact(patch.fd, BigInt(at), length) };
    const result = binding.inspect_patch(callbacks, patch.size.toString());
    patch.unchanged();
    return JSON.parse(result);
  });
}

function baseReader(base) {
  return { readSource: (at, length) => readExact(base.fd, BigInt(at), length) };
}

function streamOutput(fd) {
  let offset = 0;
  return {
    append(bytes) {
      writeExact(fd, offset, bytes);
      offset += bytes.length;
    },
  };
}

function createLinear(binding, options, metadata) {
  withInput(options.source, (source) => {
    withInput(options.target, (target) => {
      withStagedOutput(options.destination, (fd) => {
        const callbacks = {
          ...baseReader(source),
          ...streamOutput(fd),
          readTarget: (at, count) => readExact(target.fd, BigInt(at), count),
        };
        binding.write_linear_patch(callbacks, source.size.toString(), target.size.toString(), metadata);
        source.unchanged();
        target.unchanged();
      });
    });
  });
}

function routeFiles(binding, { source, targetBytes, targetHash, patches }) {
  const catalog = patches.map(file => {
    const id = path.resolve(file);
    const item = inspectFile(binding, id);
    return {
      id,
      sourceBytes: item.sourceBytes,
      sourceCRC32: item.sourceCRC32.slice(2),
      targetBytes: item.targetBytes,
      targetCRC32: item.targetCRC32.slice(2),
      patchBytes: String(item.patchBytes),
    };
  });
  return withInput(source, (base) => {
    const bytes = base.size.toString();
    const hash = binding.source_checksum(baseReader(base), bytes).slice(2);
    base.unchanged();
    const route = JSON.parse(binding.choose_route(bytes, hash, targetBytes, targetHash, catalog));
    if (route === null) {
      throw new Error("no BPS1 update route reaches the selected target");
    }
    return route;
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
    case "inspect":
      console.log(JSON.stringify(inspectFile(binding, options.patch), null, 2));
      break;
    case "apply":
      applyFile(binding, options);
      break;
    case "create":
    case "create-linear": {
      const metadata = options.metadata === undefined
        ? Buffer.alloc(0) : readBounded(options.metadata, metadataLimit);
      if (options.operation === "create-linear") {
        createLinear(binding, options, metadata);
      } else {
        const source = readBounded(options.source, plannerInputLimit);
        const target = readBounded(options.target, plannerInputLimit);
        withStagedOutput(options.destination, fd => {
          binding.write_created_patch(source, target, metadata, streamOutput(fd));
        });
      }
      break;
    }
    case "compose": {
      const first = readBounded(options.first, patchLimit);
      const second = readBounded(options.second, patchLimit);
      withStagedOutput(options.destination, fd => {
        binding.compose_patches(first, second, streamOutput(fd));
      });
      break;
    }
    case "preview": {
      const patch = readBounded(options.patch, patchLimit);
      const bytes = withInput(options.source, (base) => {
        const result = binding.preview_patch(patch, baseReader(base), base.size.toString(), options.offset, options.length);
        base.unchanged();
        return result;
      });
      withStagedOutput(options.destination, fd => writeExact(fd, 0, bytes));
      break;
    }
    case "route":
      console.log(JSON.stringify(routeFiles(binding, options), null, 2));
      break;
  }
}

main(process.argv.slice(2)).catch((error) => {
  console.error("moonbps: " + error.message);
  process.exitCode = 1;
});
