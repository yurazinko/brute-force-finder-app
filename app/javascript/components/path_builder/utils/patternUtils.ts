import { Segment, ParsedSource } from "../types"

export const triggerFlash = (message: string, type: "notice" | "error" = "notice") => {
  if (typeof window !== "undefined" && typeof (window as any).showGlobalFlash === "function") {
    (window as any).showGlobalFlash(message, type)
  }
}

export const parsePatternSegment = (part: string, isLast: boolean): Segment => {
  if (part === "**") return { mode: "deep_wildcard", value: "" }
  if (part === "*") return { mode: "folder_wildcard", value: "" }

  if (part.length > 1 && part.endsWith("*") && !part.slice(0, -1).includes("*")) {
    return {
      mode: isLast ? "suffix_wildcard" : "prefix_wildcard",
      value: part.slice(0, -1),
    }
  }

  return { mode: "exact", value: part }
}

export const parsePatternSegments = (pattern: string): Segment[] => {
  const withoutLeadingSlash = pattern.startsWith("/") ? pattern.slice(1) : pattern
  const normalized = withoutLeadingSlash.replace(/\/+$/, "")
  const parts = normalized === "" ? [""] : normalized.split("/")

  return parts.map((part, index) => parsePatternSegment(part, index === parts.length - 1))
}

export const parseSegmentInput = (value: string, isLast: boolean): Segment =>
  parsePatternSegment(value, isLast)

export const normalizePatternSegments = (segments: Segment[]): Segment[] =>
  segments.map((segment, index) => {
    const isLast = index === segments.length - 1
    if (isLast && segment.mode === "prefix_wildcard") {
      return { ...segment, mode: "suffix_wildcard" as const }
    }
    if (!isLast && segment.mode === "suffix_wildcard") {
      return { ...segment, mode: "prefix_wildcard" as const }
    }
    return segment
  })

export const appendPatternSegment = (segments: Segment[]): Segment[] =>
  normalizePatternSegments([...segments, { mode: "exact", value: "new" }])

export const serializePatternSegments = (segments: Segment[]): string => {
  const parts = segments.map((segment) => {
    if (segment.mode === "deep_wildcard") return "**"
    if (segment.mode === "folder_wildcard") return "*"
    if (segment.mode === "prefix_wildcard" || segment.mode === "suffix_wildcard") {
      return `${segment.value || "item"}*`
    }
    return segment.value
  })

  return `/${parts.join("/")}`
}

export const describePattern = (pattern: string): string => {
  const parts = pattern.split("/").filter(Boolean)
  const explanations: string[] = []

  parts.forEach((part, index) => {
    const isLast = index === parts.length - 1
    const parentPath = `/${parts.slice(0, index).join("/")}`.replace(/\/$/, "")

    if (part === "*") {
      const location = parentPath || "the home page"
      explanations.push(
        `At ${location}, this matches one page directly below it, not deeper pages.`,
      )
      return
    }

    if (part === "**") {
      const location = parentPath || "the home page"
      explanations.push(
        `Starting at ${location}, this matches the page itself and everything below it, no matter how many pages deep.`,
      )
      return
    }

    if (part.length > 1 && part.endsWith("*") && !part.slice(0, -1).includes("*")) {
      const beginning = part.slice(0, -1)
      if (isLast) {
        const addressStart = `${parentPath}/${beginning}`.replace(/^\/$/, "/")
        explanations.push(
          `The address must start with "${addressStart}". It may end there or continue into deeper pages.`,
        )
      } else {
        explanations.push(
          `At this point, the name must start with "${beginning}". The next part of the address must match what follows.`,
        )
      }
    }
  })

  if (!explanations.length) return `Only this exact address matches: ${pattern}.`
  return explanations.join(" ")
}

export const normalizeDomain = (hostname: string): string => hostname.toLowerCase().replace(/^www\./i, "")

export const pathFromUrl = (url: URL): string | null => {
  const pathname = url.pathname.replace(/\/+$/, "")
  return pathname && pathname !== "/" ? (pathname.startsWith("/") ? pathname : `/${pathname}`) : null
}

export const parseSourceInput = (raw: string): ParsedSource => {
  const lines = raw.split(/\r?\n/).map((line) => line.trim()).filter(Boolean)
  if (!lines.length) throw new Error("Enter a domain or paste a full URL.")

  const parsed = lines.map((line) => {
    const value = /^[a-z][a-z\d+.-]*:\/\//i.test(line) ? line : `https://${line}`
    const url = new URL(value)
    if (!["http:", "https:"].includes(url.protocol)) throw new Error("Only HTTP and HTTPS URLs are supported.")
    if (!url.hostname) throw new Error(`Could not read a domain from: ${line}`)
    return { domain: normalizeDomain(url.hostname), pattern: pathFromUrl(url) }
  })

  const domains = [...new Set(parsed.map((item) => item.domain))]
  if (domains.length > 1) {
    throw new Error("Use URLs from one domain per target. Create another target for a different domain.")
  }

  return {
    domain: domains[0],
    patterns: [...new Set(parsed.map((item) => item.pattern).filter((value): value is string => Boolean(value)))],
  }
}

export const isUrlLike = (value: string): boolean =>
  value.includes("://") || /^\s*[^\s/]+\.[^\s/]+\/.+/m.test(value)