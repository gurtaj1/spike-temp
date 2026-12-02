import { motion } from "framer-motion";
import { useEffect, useState, type ReactNode } from "react";

// Server HTML has opacity 0; only hydrated React runs the animation. data-hydrated turns
// "true" in the browser, so a check can tell a hydrated page from server HTML.
export function FadeIn({ children }: { children: ReactNode }) {
  const [hydrated, setHydrated] = useState(false);
  useEffect(() => setHydrated(true), []);
  return (
    <motion.div
      data-hydrated={hydrated ? "true" : "false"}
      initial={{ opacity: 0, y: 16 }}
      animate={{ opacity: 1, y: 0 }}
      transition={{ duration: 0.6 }}
    >
      {children}
    </motion.div>
  );
}
