export function Logo({ className = "h-7 w-7" }: { className?: string }) {
  return (
    <svg viewBox="0 0 32 32" className={className} aria-hidden="true">
      <rect width="32" height="32" rx="8" fill="#059669" />
      <g fill="#ecfdf5">
        <ellipse cx="16" cy="10.5" rx="3.6" ry="5" />
        <ellipse cx="16" cy="21.5" rx="3.6" ry="5" />
        <ellipse cx="10.5" cy="16" rx="5" ry="3.6" />
        <ellipse cx="21.5" cy="16" rx="5" ry="3.6" />
      </g>
      <circle cx="16" cy="16" r="3" fill="#047857" />
    </svg>
  );
}
