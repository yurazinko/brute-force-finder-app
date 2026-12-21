import { Controller } from "@hotwired/stimulus"

export default class extends Controller {
  closeBackground(event: MouseEvent): void {
    if (event.target === this.element) {
      this.dismiss()
    }
  }

  closeWithEsc(event: KeyboardEvent): void {
    if (event.key === "Escape") {
      this.dismiss()
    }
  }

  dismiss(): void {
    const frame = this.element.closest("turbo-frame") as HTMLElement | null
    if (!frame) return

    const scrollX = window.scrollX
    const scrollY = window.scrollY
    const activeElement = document.activeElement

    if (activeElement instanceof HTMLElement) {
      activeElement.blur()
    }

    frame.replaceChildren()

    const restoreScrollPosition = (): void => {
      const scrollingElement = document.scrollingElement
      if (scrollingElement) {
        scrollingElement.scrollLeft = scrollX
        scrollingElement.scrollTop = scrollY
      }

      window.scrollTo({ left: scrollX, top: scrollY, behavior: "instant" })
    }

    // Chromium can apply a late focus/layout scroll correction after a modal
    // subtree is removed. Restore immediately, after layout, and once after
    // that browser correction has had a chance to run.
    restoreScrollPosition()
    requestAnimationFrame(() => {
      restoreScrollPosition()
      requestAnimationFrame(restoreScrollPosition)
    })
    window.setTimeout(restoreScrollPosition, 100)
  }
}
